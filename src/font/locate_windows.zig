//! 導入済みのフォントを、名前から探す。Windows のレジストリにある一覧を使う。

const std = @import("std");
const windows = std.os.windows;
const Allocator = std.mem.Allocator;

pub const Found = struct {
    path: []const u8,
    /// .ttc の中の番号
    index: u32,
};

pub const default_families = [_][]const u8{ "Cascadia Mono", "Consolas" };
/// すべて使う。BIZ UDゴシックにない漢字（𠮷 など）は、MS ゴシックから出る
pub const japanese_families = [_][]const u8{ "BIZ UDGothic", "MS Gothic" };
/// 絵文字と、ほかにない記号。見つかったものをすべて使う
pub const symbol_families = [_][]const u8{ "Segoe UI Emoji", "Segoe UI Symbol" };

/// 標準の太さのものを探す。結果は arena に置く
pub fn find(arena: Allocator, env: *const std.process.Environ.Map, family: []const u8) ?Found {
    const windows_dir = env.get("SystemRoot") orelse "C:\\Windows";
    // 利用者ごとに入れたものを先に見る
    for ([_]usize{ hkey_current_user, hkey_local_machine }) |root| {
        if (findIn(arena, windows_dir, family, root)) |found| return found;
    }
    return null;
}

fn findIn(arena: Allocator, windows_dir: []const u8, family: []const u8, root: usize) ?Found {
    var entries = Entries.open(arena, windows_dir, root) orelse return null;
    defer entries.close();
    while (entries.next()) |entry| {
        if (match(entry.name, family)) |index| return .{ .path = entry.path, .index = index };
    }
    return null;
}

pub const Named = struct { name: []const u8, path: []const u8, index: u32 };

/// 標準の太さのものをすべて並べる。`find` で見つかる名前で返す
pub fn all(arena: Allocator, env: *const std.process.Environ.Map) Allocator.Error![]const Named {
    const windows_dir = env.get("SystemRoot") orelse "C:\\Windows";
    var out: std.ArrayList(Named) = .empty;
    for ([_]usize{ hkey_current_user, hkey_local_machine }) |root| {
        var entries = Entries.open(arena, windows_dir, root) orelse continue;
        defer entries.close();
        while (entries.next()) |entry| {
            const end = std.mem.lastIndexOf(u8, entry.name, " (") orelse entry.name.len;
            var it = std.mem.splitSequence(u8, entry.name[0..end], " & ");
            var index: u32 = 0;
            while (it.next()) |part| : (index += 1) {
                const name = if (std.ascii.endsWithIgnoreCase(part, " Regular")) part[0 .. part.len - " Regular".len] else part;
                if (name.len > 0 and !styled(name)) try out.append(arena, .{ .name = name, .path = entry.path, .index = index });
            }
        }
    }
    return out.items;
}

/// 太字や斜体など。家族名だけでは区別できないので、名前の終わりで見分ける
fn styled(name: []const u8) bool {
    const space = std.mem.lastIndexOfScalar(u8, name, ' ') orelse return false;
    for ([_][]const u8{
        "Bold",   "Italic",     "Oblique",    "BoldItalic", "BoldOblique", "Light",     "SemiLight", "ExtraLight",
        "Thin",   "Medium",     "SemiBold",   "DemiBold",   "ExtraBold",   "UltraBold", "Black",     "Heavy",
        "Retina", "ExtraBlack", "UltraLight",
    }) |style| if (std.ascii.eqlIgnoreCase(name[space + 1 ..], style)) return true;
    return false;
}

/// レジストリにある、名前とファイルの組
const Entries = struct {
    arena: Allocator,
    windows_dir: []const u8,
    key: windows.HANDLE,
    name_buf: []u16,
    data_buf: []u16,
    index: u32 = 0,

    const Entry = struct { name: []const u8, path: []const u8 };

    fn open(arena: Allocator, windows_dir: []const u8, root: usize) ?Entries {
        const name_buf = arena.alloc(u16, 16 * 1024) catch return null; // 値の名前の上限
        const data_buf = arena.alloc(u16, 4 * 1024) catch return null;
        var key: windows.HANDLE = undefined;
        const path = std.unicode.utf8ToUtf16LeStringLiteral("Software\\Microsoft\\Windows NT\\CurrentVersion\\Fonts");
        if (RegOpenKeyExW(root, path, 0, key_read, &key) != 0) return null;
        return .{ .arena = arena, .windows_dir = windows_dir, .key = key, .name_buf = name_buf, .data_buf = data_buf };
    }

    fn close(self: *Entries) void {
        _ = RegCloseKey(self.key);
    }

    fn next(self: *Entries) ?Entry {
        while (true) {
            var name_len: u32 = @intCast(self.name_buf.len);
            var data_len: u32 = @intCast(self.data_buf.len * 2);
            var kind: u32 = 0;
            const status = RegEnumValueW(self.key, self.index, self.name_buf.ptr, &name_len, null, &kind, @ptrCast(self.data_buf.ptr), &data_len);
            self.index += 1;
            if (status == error_more_data) continue;
            if (status != 0) return null;
            if (kind != reg_sz) continue;
            const name = std.unicode.utf16LeToUtf8Alloc(self.arena, self.name_buf[0..name_len]) catch continue;
            const file16 = std.mem.sliceTo(self.data_buf[0 .. data_len / 2], 0);
            const file = std.unicode.utf16LeToUtf8Alloc(self.arena, file16) catch continue;
            if (std.fs.path.isAbsolute(file)) return .{ .name = name, .path = file };
            // 名前だけなら Fonts フォルダにある
            if (std.mem.indexOfAny(u8, file, "/\\:") != null) continue;
            return .{ .name = name, .path = std.fs.path.join(self.arena, &.{ self.windows_dir, "Fonts", file }) catch return null };
        }
    }
};

/// `BIZ UDGothic & BIZ UDPGothic (TrueType)` のような名前の、何番目に当たるか
fn match(name: []const u8, family: []const u8) ?u32 {
    const end = std.mem.lastIndexOf(u8, name, " (") orelse name.len;
    var it = std.mem.splitSequence(u8, name[0..end], " & ");
    var index: u32 = 0;
    while (it.next()) |part| : (index += 1) {
        if (!std.ascii.startsWithIgnoreCase(part, family)) continue;
        const rest = part[family.len..];
        if (rest.len == 0 or std.ascii.eqlIgnoreCase(rest, " Regular")) return index;
    }
    return null;
}

const hkey_current_user: usize = @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000001)))));
const hkey_local_machine: usize = @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000002)))));
const key_read = 0x20019;
const reg_sz = 1;
const error_more_data = 234;

extern "advapi32" fn RegOpenKeyExW(root: usize, path: [*:0]const u16, options: u32, access: u32, key: *windows.HANDLE) callconv(.winapi) i32;
extern "advapi32" fn RegEnumValueW(key: windows.HANDLE, index: u32, name: [*]u16, name_len: *u32, reserved: ?*u32, kind: *u32, data: [*]u8, data_len: *u32) callconv(.winapi) i32;
extern "advapi32" fn RegCloseKey(key: windows.HANDLE) callconv(.winapi) i32;

test match {
    try std.testing.expectEqual(0, match("Consolas (TrueType)", "consolas"));
    try std.testing.expectEqual(0, match("Cascadia Mono Regular (TrueType)", "Cascadia Mono"));
    try std.testing.expectEqual(null, match("Consolas Bold (TrueType)", "Consolas"));
    try std.testing.expectEqual(1, match("BIZ UDGothic & BIZ UDPGothic (TrueType);", "BIZ UDPGothic"));
    try std.testing.expectEqual(null, match("BIZ UDGothic Bold & BIZ UDPGothic Bold (TrueType);", "BIZ UDPGothic"));
}

test styled {
    for ([_][]const u8{ "Consolas Bold", "Cascadia Code SemiBold", "Consolas Bold Italic" }) |name| try std.testing.expect(styled(name));
    for ([_][]const u8{ "Consolas", "HackGen Console NF", "Bold" }) |name| try std.testing.expect(!styled(name));
}

test find {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var env: std.process.Environ.Map = .init(arena.allocator());
    const found = find(arena.allocator(), &env, "Consolas") orelse return error.SkipZigTest;
    try std.testing.expect(std.ascii.endsWithIgnoreCase(found.path, ".ttf"));
    const data = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, found.path, arena.allocator(), .limited(64 << 20));
    const m = @import("font_file.zig").metrics(data, found.index).?;
    try std.testing.expect(m.height_per_em > 0.8 and m.height_per_em < 2);
}
