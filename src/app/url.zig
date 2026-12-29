//! 画面にある URL を見つけて、ブラウザーで開く。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const grid_mod = @import("../vt/grid.zig");
const Grid = grid_mod.Grid;
const Place = grid_mod.Place;
const links = @import("../vt/links.zig");
const selection = @import("selection.zig");

/// 見つけた URL と、それが付いている文字
pub const Found = struct {
    /// 受け取った側が解放する
    url: []u8,
    /// そのまま書かれた URL の範囲
    range: ?selection.Range = null,
    /// アプリが付けたリンクの番号。同じ番号の文字は、すべて同じ所を指す
    link: u16 = 0,
};

/// place の文字が URL の一部なら、その URL
pub fn at(grid: *const Grid, gpa: Allocator, place: Place) ?Found {
    const line = grid.line(place.line) orelse return null;
    const link = line.get(place.col).pen.link;
    if (grid.links.get(link)) |url| return .{ .url = gpa.dupe(u8, url) catch return null, .link = link };

    // 折り返しをたどり、URL に使える文字が続く範囲を集める
    if (charAt(grid, place) == null) return null;
    var first = place;
    var before: usize = 0;
    while (before < links.max_len) : (before += 1) {
        const p = selection.previous(grid, first) orelse break;
        if (charAt(grid, p) == null) break;
        first = p;
    }
    var text: [2 * links.max_len]u8 = undefined;
    var places: [2 * links.max_len]Place = undefined;
    var len: usize = 0;
    var p = first;
    while (len < text.len) {
        text[len] = charAt(grid, p) orelse break;
        places[len] = p;
        len += 1;
        p = selection.next(grid, p) orelse break;
    }
    const start = startOf(text[0 .. before + 1]) orelse
        // 種類の途中（https の上）を指している
        std.mem.indexOf(u8, text[0..@min(len, before + "https://".len)], "http") orelse return null;
    const url = trim(text[start..len]);
    if (before < start or before >= start + url.len or !links.openable(url)) return null;
    const last = places[start + url.len - 1];
    return .{
        .url = gpa.dupe(u8, url) catch return null,
        .range = .{ .from = places[start], .to = .{ .line = last.line, .col = last.col + 1 } },
    };
}

fn charAt(grid: *const Grid, place: Place) ?u8 {
    const view = (grid.line(place.line) orelse return null).get(place.col);
    return if (view.width == 1 and view.rest.len == 0 and links.isUrlChar(view.char)) @intCast(view.char) else null;
}

/// 一番前の始まり。URL の中に別の URL が入っていることがある
fn startOf(text: []const u8) ?usize {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, text, from, "http")) |i| : (from = i + 1) {
        for ([_][]const u8{ "https://", "http://" }) |scheme| if (std.mem.startsWith(u8, text[i..], scheme)) return i;
    }
    return null;
}

/// 後ろに付いた、文の句読点と、対になっていない括弧を除く
fn trim(text: []const u8) []const u8 {
    var url = text;
    while (url.len > 0) : (url.len -= 1) {
        const pair: u8 = switch (url[url.len - 1]) {
            '.', ',', ';', ':', '!', '?', '\'', '*' => continue,
            ')' => '(',
            ']' => '[',
            else => break,
        };
        if (std.mem.count(u8, url, url[url.len - 1 ..]) <= std.mem.count(u8, url, &.{pair})) break;
    }
    return url;
}

/// 既定のブラウザーで開く
pub fn open(gpa: Allocator, io: std.Io, url: []const u8) !void {
    if (!links.openable(url)) return error.NotOpenable;
    if (builtin.os.tag == .windows) {
        const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, url);
        defer gpa.free(wide);
        const show_normal = 1;
        // 32 以下は失敗
        if (@intFromPtr(ShellExecuteW(null, std.unicode.utf8ToUtf16LeStringLiteral("open"), wide, null, null, show_normal)) <= 32) return error.OpenFailed;
        return;
    }
    const child = try std.process.spawn(io, .{ .argv = &.{ "xdg-open", url }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    // 終わるのを待たないと、終わったプロセスが残る。ブラウザーが閉じるまで戻らないこともある
    const thread = std.Thread.spawn(.{}, reap, .{ io, child }) catch return;
    thread.detach();
}

fn reap(io: std.Io, child: std.process.Child) void {
    var c = child;
    _ = c.wait(io) catch {};
}

extern "shell32" fn ShellExecuteW(window: ?*anyopaque, verb: [*:0]const u16, file: [*:0]const u16, args: ?[*:0]const u16, dir: ?[*:0]const u16, show: c_int) callconv(.winapi) ?*anyopaque;

const testing = std.testing;
const core = @import("../vt/core.zig");

const Fixture = struct {
    grid: Grid,
    vt: core.VtCore,

    fn init(self: *Fixture, cols: u16, rows: u16) !void {
        const size: core.Size = .{ .cols = cols, .rows = rows };
        self.grid = try .init(testing.allocator, size, 100);
        self.vt = .init(testing.allocator, .{ .size = size }, .{ .context = self, .send = receive });
    }

    fn deinit(self: *Fixture) void {
        self.vt.deinit();
        self.grid.deinit();
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Fixture = @ptrCast(@alignCast(context));
        self.grid.apply(event);
    }

    fn expect(self: *Fixture, line: u64, col: u16, expected: ?[]const u8) !void {
        errdefer std.debug.print("{d} 行 {d} 桁\n", .{ line, col });
        const found = at(&self.grid, testing.allocator, .{ .line = line, .col = col }) orelse return testing.expectEqual(null, expected);
        defer testing.allocator.free(found.url);
        try testing.expectEqualStrings(expected orelse return error.TestUnexpectedResult, found.url);
        // そのまま書かれたものは、範囲の文字が URL と同じ
        if (found.range) |r| {
            const text = try self.grid.textAlloc(testing.allocator, r.from, r.to);
            defer testing.allocator.free(text);
            try testing.expectEqualStrings(found.url, text);
        }
    }
};

test "そのまま書かれた URL" {
    var f: Fixture = undefined;
    try f.init(60, 8);
    defer f.deinit();
    f.vt.write("見て https://a.jp/x。(http://b.jp/c_(d)). http:// ftp://c.jp\r\n" ++
        "[t](https://a.jp/?q=1&r=2), https://w.jp/https://a.jp/z \"http://q.jp\"\r\n");
    try f.expect(0, 4, null);
    for ([_]u16{ 5, 9, 12, 18 }) |col| try f.expect(0, col, "https://a.jp/x");
    try f.expect(0, 19, null); // 。
    try f.expect(0, 21, null); // (
    try f.expect(0, 22, "http://b.jp/c_(d)");
    try f.expect(0, 38, "http://b.jp/c_(d)");
    try f.expect(0, 39, null); // 余った )
    try f.expect(0, 43, null); // 行き先がない
    try f.expect(0, 52, null); // 開かない種類
    try f.expect(1, 0, null);
    try f.expect(1, 4, "https://a.jp/?q=1&r=2");
    try f.expect(1, 50, "https://w.jp/https://a.jp/z");
    try f.expect(9, 0, null);
}

test "折り返した URL" {
    var f: Fixture = undefined;
    try f.init(10, 5);
    defer f.deinit();
    f.vt.write("ab https://a.jp/12345678 c\r\nhttps://b.jp");
    for ([_]u64{ 0, 1, 2 }) |line| try f.expect(line, 3, "https://a.jp/12345678");
    try f.expect(2, 5, null);
    // 並べ直しても、同じもの
    f.vt.resize(.{ .cols = 30, .rows = 5 });
    try f.expect(0, 20, "https://a.jp/12345678");
}

test "アプリが付けたリンク" {
    var f: Fixture = undefined;
    try f.init(10, 3);
    defer f.deinit();
    f.vt.write("\x1b]8;;https://a.jp/\x07漢\x1b[31mb\x1b[0mc\x1b]8;;\x07d\x1b]8;id=1;file:///etc/passwd\x1b\\e\x1b]8;;\x07");
    for ([_]u16{ 0, 1, 2, 3 }) |col| try f.expect(0, col, "https://a.jp/");
    try f.expect(0, 4, null);
    try f.expect(0, 5, null);
    // カーソルを戻しても、リンクは戻らない
    f.vt.write("\x1b[2;1H\x1b]8;;https://b.jp/\x07\x1b7\x1b]8;;\x07\x1b8x");
    try f.expect(1, 0, null);
    // 書き換えて流れた後も残る。消した所には付かない
    f.vt.write("\x1b[3;1H\x1b]8;;https://c.jp/\x07y\x1b[K\r\n\r\n\r\n");
    try f.expect(0, 0, "https://a.jp/");
    try f.expect(2, 0, "https://c.jp/");
    try f.expect(2, 1, null);
}

test "使わなくなったリンクは捨て、画面と履歴にあるものは残す" {
    var f: Fixture = undefined;
    try f.init(10, 2);
    defer f.deinit();
    f.vt.write("\x1b]8;;https://old.jp/\x07a\x1b]8;;\x07\r\n\r\n\r\n");
    var buf: [64]u8 = undefined;
    for (0..20_000) |i| f.vt.write(try std.fmt.bufPrint(&buf, "\r\x1b]8;;https://n.jp/{d}\x07b", .{i}));
    try testing.expect(f.grid.links.urls.items.len < 3000);
    try f.expect(0, 0, "https://old.jp/");
    try f.expect(3, 0, "https://n.jp/19999");
}
