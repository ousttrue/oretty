//! 画面と履歴から文字を探す。欄と移動は `copy_mode.zig`

const std = @import("std");
const Allocator = std.mem.Allocator;
const grid_mod = @import("../vt/grid.zig");
const Grid = grid_mod.Grid;
const Place = grid_mod.Place;
const selection = @import("selection.zig");
const Range = selection.Range;
const LineEdit = @import("line_edit.zig").LineEdit;

/// 探す文字。英字の大文字を含まなければ、大文字と小文字を区別しない
pub const Query = struct {
    chars: [LineEdit.max_len]u21 = undefined,
    len: usize = 0,
    ignore_case: bool = true,

    pub fn init(text: []const u8) Query {
        var self: Query = .{};
        var it = (std.unicode.Utf8View.init(text) catch return self).iterator();
        while (it.nextCodepoint()) |c| {
            if (isSelector(c)) continue;
            if (self.len == self.chars.len) break;
            self.chars[self.len] = c;
            self.len += 1;
            if (c >= 'A' and c <= 'Z') self.ignore_case = false;
        }
        return self;
    }

    pub fn eql(a: *const Query, b: *const Query) bool {
        return std.mem.eql(u21, a.chars[0..a.len], b.chars[0..b.len]);
    }

    fn matches(self: *const Query, i: usize, c: u21) bool {
        const char: u21 = if (c == 0) ' ' else if (self.ignore_case and c >= 'A' and c <= 'Z') c + 32 else c;
        return self.chars[i] == char;
    }

    /// at から始まっていれば、その範囲
    fn matchAt(self: *const Query, grid: *const Grid, at: Place) ?Range {
        var place = at;
        var i: usize = 0;
        while (true) {
            const view = (grid.line(place.line) orelse return null).get(place.col);
            if (view.width > 0) {
                if (!self.matches(i, view.char)) return null;
                i += 1;
                for (view.rest) |c| {
                    if (i == self.len) break;
                    if (isSelector(c)) continue;
                    if (!self.matches(i, c)) return null;
                    i += 1;
                }
                if (i == self.len) return .{ .from = at, .to = .{ .line = place.line, .col = place.col + view.width } };
            } else if (i == 0) return null;
            place = selection.next(grid, place) orelse return null;
        }
    }

    /// before より前から始まる、一番近いもの
    pub fn backward(self: *const Query, grid: *const Grid, before: Place) ?Range {
        if (self.len == 0) return null;
        var number = @min(before.line + 1, grid.end());
        while (number > grid.oldest()) {
            number -= 1;
            var col = if (number == before.line) @min(before.col, grid.size.cols) else grid.size.cols;
            while (col > 0) {
                col -= 1;
                if (self.matchAt(grid, .{ .line = number, .col = col })) |r| return r;
            }
        }
        return null;
    }

    /// from か、それより後から始まる、一番近いもの。end の行からは探さない
    pub fn forward(self: *const Query, grid: *const Grid, from: Place, end: u64) ?Range {
        if (self.len == 0) return null;
        var number = @max(from.line, grid.oldest());
        while (number < @min(end, grid.end())) : (number += 1) {
            var col = if (number == from.line) from.col else 0;
            while (col < grid.size.cols) : (col += 1) {
                if (self.matchAt(grid, .{ .line = number, .col = col })) |r| return r;
            }
        }
        return null;
    }

    /// top から rows 行の間に見えるものを、すべて足す
    pub fn visible(self: *const Query, grid: *const Grid, top: u64, rows: u16, gpa: Allocator, out: *std.ArrayList(Range)) Allocator.Error!void {
        // 上の行から折り返して続くものもある
        const above = 2 * self.len / @max(1, grid.size.cols) + 1;
        var from: Place = .{ .line = top -| above, .col = 0 };
        while (self.forward(grid, from, top + rows)) |r| : (from = r.to) {
            if (r.to.line >= top) try out.append(gpa, r);
        }
    }
};

/// 絵文字の見た目だけを選ぶ文字。打てないので、ないものとして比べる
fn isSelector(c: u21) bool {
    return c == 0xFE0E or c == 0xFE0F;
}

const testing = std.testing;
const core = @import("../vt/core.zig");

const Fixture = struct {
    grid: Grid,
    vt: core.VtCore,

    fn init(self: *Fixture, cols: u16, rows: u16, history: usize) !void {
        const size: core.Size = .{ .cols = cols, .rows = rows };
        self.grid = try .init(testing.allocator, size, history);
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

    /// 新しいほうから順に、始まりの位置を比べる。逆向きと、見えているものの一覧も同じになること
    fn expect(self: *Fixture, text: []const u8, expected: []const [2]u16) !void {
        errdefer std.debug.print("探した文字: {s}\n", .{text});
        const q: Query = .init(text);
        var at: Place = .{ .line = self.grid.end(), .col = 0 };
        for (expected) |e| {
            at = (q.backward(&self.grid, at) orelse return error.TestUnexpectedResult).from;
            try testing.expectEqual(Place{ .line = e[0], .col = e[1] }, at);
        }
        try testing.expectEqual(null, q.backward(&self.grid, at));
        var found: std.ArrayList(Range) = .empty;
        defer found.deinit(testing.allocator);
        try q.visible(&self.grid, self.grid.oldest(), @intCast(self.grid.end() - self.grid.oldest()), testing.allocator, &found);
        try testing.expectEqual(expected.len, found.items.len);
        for (found.items, 0..) |r, i| {
            const e = expected[expected.len - 1 - i];
            try testing.expectEqual(Place{ .line = e[0], .col = e[1] }, r.from);
        }
    }
};

test "画面と履歴を、両方向に探す" {
    var f: Fixture = undefined;
    try f.init(10, 2, 10);
    defer f.deinit();
    f.vt.write("Error one\r\nok\r\nerror two\r\nan error");
    try f.expect("error", &.{ .{ 3, 3 }, .{ 2, 0 }, .{ 0, 0 } });
    // 大文字を含めば区別する
    try f.expect("Error", &.{.{ 0, 0 }});
    try f.expect("ERROR", &.{});
    try f.expect("", &.{});
    try f.expect("k", &.{.{ 1, 1 }});
    // 行をまたがない
    try f.expect("ok error", &.{});
    // なくなった行と、終わりより後ろからでも探せる
    const q: Query = .init("error");
    try testing.expectEqual(null, q.forward(&f.grid, .{ .line = 90, .col = 0 }, f.grid.end()));
    try testing.expectEqual(3, q.backward(&f.grid, .{ .line = 90, .col = 0 }).?.from.line);
}

test "全角、結合文字、折り返し" {
    var f: Fixture = undefined;
    try f.init(5, 4, 10);
    defer f.deinit();
    // 2つ目の「漢」は入らずに次の行へ送られ、行末が1桁空く
    f.vt.write("漢字漢字x\r\nか\u{3099}a❤\u{FE0F}b");
    try f.expect("漢字", &.{ .{ 1, 0 }, .{ 0, 0 } });
    try f.expect("字漢", &.{.{ 0, 2 }});
    try f.expect("字x", &.{.{ 1, 2 }});
    try f.expect("か\u{3099}a", &.{.{ 2, 0 }});
    try f.expect("❤b", &.{.{ 2, 3 }});
    const r = Query.init("字漢").backward(&f.grid, .{ .line = 9, .col = 0 }).?;
    try testing.expectEqual(Place{ .line = 1, .col = 2 }, r.to);
}

test "見えている範囲より上から続くものも含める" {
    var f: Fixture = undefined;
    try f.init(4, 2, 10);
    defer f.deinit();
    f.vt.write("abcdefghij");
    var found: std.ArrayList(Range) = .empty;
    defer found.deinit(testing.allocator);
    const q: Query = .init("cdef");
    try q.visible(&f.grid, 1, 2, testing.allocator, &found);
    try testing.expectEqual(1, found.items.len);
    try testing.expectEqual(Place{ .line = 1, .col = 2 }, found.items[0].to);
    found.clearRetainingCapacity();
    try q.visible(&f.grid, 2, 1, testing.allocator, &found);
    try testing.expectEqual(0, found.items.len);
}
