//! シェルが知らせてきた作業フォルダ（OSC 7 と、Windows 向けの OSC 9;9）を読む。
//!
//! 端末の出力は信用できないので、この機械のものだと分かる絶対パスだけを使う。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Reported = @import("../vt/core.zig").Reported;

const max_len = 4096;
/// Windows の `COMPUTERNAME` は、ここで切れている
const max_netbios = 15;

/// 知らせてきたシェルのいる機械
pub const Origin = union(enum) { unknown, local, remote: []const u8 };

pub fn origin(reported: Reported, host: []const u8) Origin {
    return originFor(reported, host, builtin.os.tag == .windows);
}

fn originFor(reported: Reported, host: []const u8, windows: bool) Origin {
    const url = switch (reported) {
        .url => |url| url,
        .path => return if (windows) .local else .unknown,
    };
    const scheme = "file://";
    if (url.len > max_len or !std.ascii.startsWithIgnoreCase(url, scheme)) return .unknown;
    const rest = url[scheme.len..];
    const name = rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse return .unknown];
    return if (isLocal(name, host, windows)) .local else .{ .remote = name };
}

/// 使えなければ null。host はこの機械の名前
pub fn parse(gpa: Allocator, reported: Reported, host: []const u8) ?[]u8 {
    return parseFor(gpa, reported, host, builtin.os.tag == .windows);
}

fn parseFor(gpa: Allocator, reported: Reported, host: []const u8, windows: bool) ?[]u8 {
    const path = switch (reported) {
        .url => |url| blk: {
            const scheme = "file://";
            if (url.len > max_len or !std.ascii.startsWithIgnoreCase(url, scheme)) return null;
            const rest = url[scheme.len..];
            const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
            // SSH の先のフォルダを、手元のものと取り違えない
            if (!isLocal(rest[0..slash], host, windows)) return null;
            const buf = gpa.dupe(u8, rest[slash..]) catch return null;
            defer gpa.free(buf);
            const decoded = std.Uri.percentDecodeInPlace(buf);
            // `/C:/Users`
            const start: usize = if (windows) 1 else 0;
            break :blk gpa.dupe(u8, decoded[start..]) catch return null;
        },
        .path => |text| blk: {
            // 相手の名前が付いていないので、Windows の形のものだけを、Windows でだけ使う
            if (!windows or text.len > max_len) return null;
            break :blk gpa.dupe(u8, std.mem.trim(u8, text, "\"")) catch return null;
        },
    };
    if (usable(path, windows)) {
        if (windows) std.mem.replaceScalar(u8, path, '/', '\\');
        return path;
    }
    gpa.free(path);
    return null;
}

fn isLocal(name: []const u8, host: []const u8, windows: bool) bool {
    if (name.len == 0 or std.ascii.eqlIgnoreCase(name, "localhost")) return true;
    if (host.len == 0) return false;
    return std.ascii.eqlIgnoreCase(if (windows) name[0..@min(name.len, max_netbios)] else name, host);
}

fn usable(path: []const u8, windows: bool) bool {
    for (path) |c| if (std.ascii.isControl(c)) return false;
    if (!windows) return path.len > 0 and path[0] == '/';
    // `\\server\share` は、開くだけで相手に認証情報を送ることがある
    return path.len >= 3 and std.ascii.isAlphabetic(path[0]) and path[1] == ':' and (path[2] == '\\' or path[2] == '/');
}

pub const HostBuf = [if (builtin.os.tag == .windows) 64 else std.posix.HOST_NAME_MAX]u8;

/// この機械の名前。分からなければ空
pub fn hostName(env: *const std.process.Environ.Map, buf: *HostBuf) []const u8 {
    if (builtin.os.tag != .windows) return std.posix.gethostname(buf) catch "";
    const name = env.get("COMPUTERNAME") orelse return "";
    const n = @min(name.len, buf.len);
    @memcpy(buf[0..n], name[0..n]);
    return buf[0..n];
}

/// 今もあって、開けるフォルダか
pub fn exists(io: std.Io, path: []const u8) bool {
    var dir = std.Io.Dir.openDirAbsolute(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

const testing = std.testing;

fn expect(expected: ?[]const u8, reported: Reported, windows: bool) !void {
    const path = parseFor(testing.allocator, reported, "MYPC", windows);
    defer if (path) |p| testing.allocator.free(p);
    if (expected) |e| try testing.expectEqualStrings(e, path orelse return error.Rejected) else try testing.expectEqual(null, path);
}

test origin {
    try testing.expectEqualStrings("db1", originFor(.{ .url = "file://db1/home/me" }, "MYPC", false).remote);
    try testing.expectEqual(.local, std.meta.activeTag(originFor(.{ .url = "file://mypc/home/me" }, "MYPC", false)));
    try testing.expectEqual(.local, std.meta.activeTag(originFor(.{ .path = "C:\\a" }, "MYPC", true)));
    for ([_][]const u8{ "http://a/b", "file://a", "" }) |bad| try testing.expectEqual(.unknown, std.meta.activeTag(originFor(.{ .url = bad }, "MYPC", false)));
}

test "OSC 7" {
    try expect("/home/me", .{ .url = "file://mypc/home/me" }, false);
    try expect("/a b/漢字%", .{ .url = "file:///a%20b/%E6%BC%A2字%" }, false);
    try expect("/", .{ .url = "file://localhost/" }, false);
    try expect("C:\\Users\\me", .{ .url = "file://MYPC/C:/Users/me" }, true);
    // ほかの機械、形が違う、制御文字
    for ([_][]const u8{ "file://server/home/me", "file://mypc", "http://mypc/a", "/home/me", "", "file:///a%00b", "file:///a%0Ab" }) |bad| {
        try expect(null, .{ .url = bad }, false);
        try expect(null, .{ .url = bad }, true);
    }
    // WSL のパス、ネットワークのパス
    for ([_][]const u8{ "file://mypc/home/me", "file:////server/share", "file:///%5C%5Cserver%5Cshare", "file:///C:", "file:///" }) |bad| {
        try expect(null, .{ .url = bad }, true);
    }
}

test "OSC 9;9" {
    try expect("C:\\Users\\me", .{ .path = "\"C:\\Users\\me\"" }, true);
    try expect("C:\\", .{ .path = "C:\\" }, true);
    for ([_][]const u8{ "", "\"", "\\\\server\\share", "//server/share", "\\\\?\\C:\\a", "a\\b", "C:a", "/home/me" }) |bad| try expect(null, .{ .path = bad }, true);
    try expect(null, .{ .path = "/home/me" }, false);
}

test hostName {
    var env = try testing.environ.createMap(testing.allocator);
    defer env.deinit();
    var buf: HostBuf = undefined;
    try testing.expect(hostName(&env, &buf).len > 0);
}
