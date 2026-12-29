//! 文字の選択。端は Grid の目印で持つので、画面が流れても同じ文字を指し続ける。

const std = @import("std");
const Allocator = std.mem.Allocator;
const grid_mod = @import("../vt/grid.zig");
const Grid = grid_mod.Grid;
const Place = grid_mod.Place;

pub const Unit = enum {
    /// 文字の境目から境目まで
    char,
    /// 端の文字を含む
    cell,
    word,
    line,
    /// 矩形。端の文字を含む
    block,
};

/// to は含まない。to.col は桁数と同じになりうる
pub const Range = struct {
    from: Place,
    to: Place,
    /// 矩形。どの行も from.col から to.col まで
    block: bool = false,
};

/// セルと、その左右どちらの端か。目印はセルしか指せない
const Edge = struct {
    mark: grid_mod.MarkId,
    after: bool,

    fn init(grid: *Grid, place: Place) Allocator.Error!Edge {
        const after = place.col >= grid.size.cols;
        return .{
            .mark = try grid.addMark(.{ .line = place.line, .col = if (after) grid.size.cols - 1 else place.col }),
            .after = after,
        };
    }

    fn get(self: Edge, grid: *const Grid) ?Place {
        var place = grid.markPlace(self.mark) orelse return null;
        // 画面を縮めると、右に隠れることがある
        place.col = @min(place.col + @intFromBool(self.after), grid.size.cols);
        return place;
    }
};

const Span = struct {
    from: Edge,
    to: Edge,

    fn init(grid: *Grid, r: Range) Allocator.Error!Span {
        const from: Edge = try .init(grid, r.from);
        errdefer grid.removeMark(from.mark);
        return .{ .from = from, .to = try .init(grid, r.to) };
    }

    fn deinit(self: Span, grid: *Grid) void {
        grid.removeMark(self.from.mark);
        grid.removeMark(self.to.mark);
    }
};

pub const Selection = struct {
    unit: Unit,
    /// 最初に選んだ範囲。伸ばしても、必ず含む
    anchor: Span,
    head: Span,

    /// place の col は、一番近い文字の境目
    pub fn init(grid: *Grid, place: Place, unit: Unit) Allocator.Error!Selection {
        const r = expand(grid, place, unit);
        const anchor: Span = try .init(grid, r);
        errdefer anchor.deinit(grid);
        return .{ .unit = unit, .anchor = anchor, .head = try .init(grid, r) };
    }

    pub fn deinit(self: Selection, grid: *Grid) void {
        self.anchor.deinit(grid);
        self.head.deinit(grid);
    }

    pub fn extend(self: *Selection, grid: *Grid, place: Place) Allocator.Error!void {
        const head: Span = try .init(grid, expand(grid, place, self.unit));
        self.head.deinit(grid);
        self.head = head;
    }

    /// 選んだ行がなくなったか、空なら null
    pub fn range(self: *const Selection, grid: *const Grid) ?Range {
        const a = self.anchor.from.get(grid) orelse return null;
        const b = self.anchor.to.get(grid) orelse return null;
        const c = self.head.from.get(grid) orelse return null;
        const d = self.head.to.get(grid) orelse return null;
        if (self.unit == .block) return .{
            .from = .{ .line = @min(a.line, c.line), .col = @min(a.col, c.col) },
            .to = .{ .line = @max(b.line, d.line), .col = @max(b.col, d.col) },
            .block = true,
        };
        const from = if (c.before(a)) c else a;
        const to = if (b.before(d)) d else b;
        return if (from.before(to)) .{ .from = from, .to = to } else null;
    }
};

/// その行で選ばれている桁。全角文字は、半分だけ選ばれないようにする
pub fn columns(grid: *const Grid, r: Range, number: u64) ?struct { from: usize, to: usize } {
    if (number < r.from.line or number > r.to.line) return null;
    const line = grid.line(number) orelse return null;
    var from: usize = if (r.block or number == r.from.line) r.from.col else 0;
    var to: usize = if (r.block or number == r.to.line) @min(r.to.col, grid.size.cols) else grid.size.cols;
    if (from >= to) return null;
    if (from > 0 and line.get(from).width == 0) from -= 1;
    if (to < grid.size.cols and line.get(to).width == 0) to += 1;
    return .{ .from = from, .to = to };
}

fn expand(grid: *const Grid, place: Place, unit: Unit) Range {
    switch (unit) {
        .char => return .{ .from = place, .to = place },
        .cell, .block => {
            const line = grid.line(place.line) orelse return .{ .from = place, .to = place };
            const col = if (place.col > 0 and line.get(place.col).width == 0) place.col - 1 else place.col;
            return .{ .from = .{ .line = place.line, .col = col }, .to = .{ .line = place.line, .col = col + @max(1, line.get(col).width) } };
        },
        .line => {
            var first = place.line;
            var last = place.line;
            while (first > grid.oldest() and grid.line(first - 1).?.wrapped) first -= 1;
            while (last + 1 < grid.end() and grid.line(last).?.wrapped) last += 1;
            return .{ .from = .{ .line = first, .col = 0 }, .to = .{ .line = last, .col = grid.size.cols } };
        },
        .word => {
            var at: Place = .{ .line = place.line, .col = @min(place.col, grid.size.cols - 1) };
            if (isGap(grid, at)) at.col -= 1;
            const class = classAt(grid, at);
            var from = at;
            while (previous(grid, from)) |p| {
                if (classAt(grid, p) != class) break;
                from = p;
            }
            var last = at;
            while (next(grid, last)) |p| {
                if (classAt(grid, p) != class) break;
                last = p;
            }
            return .{ .from = from, .to = .{ .line = last.line, .col = last.col + 1 } };
        },
    }
}

pub fn wordAt(grid: *const Grid, place: Place) Range {
    return expand(grid, place, .word);
}

/// 選んだ文字。呼び出し側が解放する
pub fn textAlloc(grid: *const Grid, gpa: Allocator, r: Range) Allocator.Error![]u8 {
    if (!r.block) return grid.textAlloc(gpa, r.from, r.to);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var number = @max(r.from.line, grid.oldest());
    while (number <= r.to.line and number < grid.end()) : (number += 1) {
        if (number > r.from.line) try out.append(gpa, '\n');
        const c = columns(grid, r, number) orelse continue;
        const text = try grid.textAlloc(gpa, .{ .line = number, .col = @intCast(c.from) }, .{ .line = number, .col = @intCast(c.to) });
        defer gpa.free(text);
        try out.appendSlice(gpa, std.mem.trimEnd(u8, text, " "));
    }
    return out.toOwnedSlice(gpa);
}

/// 折り返しをたどった前の桁
pub fn previous(grid: *const Grid, p: Place) ?Place {
    if (p.col > 0) return .{ .line = p.line, .col = p.col - 1 };
    if (p.line <= grid.oldest() or !grid.line(p.line - 1).?.wrapped) return null;
    const last: Place = .{ .line = p.line - 1, .col = grid.size.cols - 1 };
    return if (isGap(grid, last)) .{ .line = last.line, .col = last.col - 1 } else last;
}

/// 全角文字が入らず、次の行へ送って空いた桁
fn isGap(grid: *const Grid, p: Place) bool {
    if (p.col == 0 or p.col + 1 != grid.size.cols) return false;
    const line = grid.line(p.line) orelse return false;
    const view = line.get(p.col);
    return line.wrapped and view.char == 0 and view.width == 1;
}

/// 折り返しをたどった次の桁
pub fn next(grid: *const Grid, p: Place) ?Place {
    const right: Place = .{ .line = p.line, .col = p.col + 1 };
    if (right.col < grid.size.cols and !isGap(grid, right)) return right;
    if (p.line + 1 >= grid.end() or !grid.line(p.line).?.wrapped) return null;
    return .{ .line = p.line + 1, .col = 0 };
}

pub const Class = enum { space, word, hiragana, katakana, kanji, symbol, other };

pub fn classAt(grid: *const Grid, p: Place) Class {
    const line = grid.line(p.line) orelse return .space;
    var view = line.get(p.col);
    if (view.width == 0 and p.col > 0) view = line.get(p.col - 1);
    return switch (view.char) {
        0, ' ', 0x3000 => .space,
        // パスや URL を1語として選べるようにする
        'a'...'z', 'A'...'Z', '0'...'9', '_', '-', '.', '/', '\\', '~', ':', '@', '%', '+', '#', '?', '&', '=' => .word,
        0x3041...0x309F => .hiragana,
        0x30A1...0x30FA, 0x30FC...0x30FF, 0xFF66...0xFF9F => .katakana,
        0x3005...0x3007, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF => .kanji,
        0x2000...0x2BFF, 0x3001...0x3004, 0x3008...0x3020, 0x30FB, 0xFF01...0xFF0F, 0xFF1A...0xFF20 => .symbol,
        else => if (view.char < 0x7F) .symbol else .other,
    };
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

    fn expect(self: *Fixture, s: Selection, text: ?[]const u8) !void {
        const r = s.range(&self.grid) orelse return testing.expectEqual(null, text);
        const got = try self.grid.textAlloc(testing.allocator, r.from, r.to);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(text orelse return error.TestUnexpectedResult, got);
    }
};

test "文字の選択は、両方向に伸ばせる" {
    var f: Fixture = undefined;
    try f.init(10, 3, 10);
    defer f.deinit();
    f.vt.write("abcdef\r\nxyz");
    var s: Selection = try .init(&f.grid, .{ .line = 0, .col = 2 }, .char);
    defer s.deinit(&f.grid);
    try f.expect(s, null);
    try s.extend(&f.grid, .{ .line = 0, .col = 4 });
    try f.expect(s, "cd");
    try s.extend(&f.grid, .{ .line = 0, .col = 0 });
    try f.expect(s, "ab");
    try s.extend(&f.grid, .{ .line = 1, .col = 10 });
    try f.expect(s, "cdef\nxyz");
}

test "単語と行" {
    var f: Fixture = undefined;
    try f.init(10, 4, 10);
    defer f.deinit();
    // 2行目へ折り返す
    f.vt.write("ab /usr/local/x (漢字かな)");
    const Case = struct { u64, u16, []const u8 };
    for ([_]Case{
        .{ 0, 5, "/usr/local/x" }, .{ 1, 1, "/usr/local/x" }, .{ 0, 0, "ab" },
        .{ 1, 8, "漢字" },
        .{ 1, 9, "漢字" },
        .{ 2, 3, "かな" },
    }) |c| {
        const s: Selection = try .init(&f.grid, .{ .line = c[0], .col = c[1] }, .word);
        defer s.deinit(&f.grid);
        try f.expect(s, c[2]);
    }
    var s: Selection = try .init(&f.grid, .{ .line = 1, .col = 3 }, .line);
    defer s.deinit(&f.grid);
    try f.expect(s, "ab /usr/local/x (漢字かな)");

    // 単語で始めたら、逆に伸ばしても最初の単語を含む
    var w: Selection = try .init(&f.grid, .{ .line = 1, .col = 8 }, .word);
    defer w.deinit(&f.grid);
    try w.extend(&f.grid, .{ .line = 0, .col = 0 });
    try f.expect(w, "ab /usr/local/x (漢字");
}

test "選んだ文字は、流れても変わらず、消えれば外れる" {
    var f: Fixture = undefined;
    try f.init(10, 2, 2);
    defer f.deinit();
    f.vt.write("one\r\ntwo");
    var s: Selection = try .init(&f.grid, .{ .line = 0, .col = 1 }, .word);
    defer s.deinit(&f.grid);
    f.vt.write("\r\nthree\r\nfour");
    try f.expect(s, "one");
    f.vt.write("\x1b[?1049h");
    try f.expect(s, null);
    f.vt.write("\x1b[?1049l");
    try f.expect(s, "one");
    f.vt.write("\r\nfive");
    try f.expect(s, null);
    // 目印を使い回し、増え続けない
    const count = f.grid.marks.items.len;
    for (0..20) |i| try s.extend(&f.grid, .{ .line = f.grid.firstVisible(), .col = @intCast(i % 10) });
    try testing.expect(f.grid.marks.items.len <= count + 2);
}

test columns {
    var f: Fixture = undefined;
    try f.init(8, 2, 0);
    defer f.deinit();
    f.vt.write("a漢字b");
    const c = columns(&f.grid, .{ .from = .{ .line = 0, .col = 2 }, .to = .{ .line = 0, .col = 4 } }, 0).?;
    try testing.expectEqual(1, c.from);
    try testing.expectEqual(5, c.to);
    try testing.expectEqual(null, columns(&f.grid, .{ .from = .{ .line = 0, .col = 2 }, .to = .{ .line = 0, .col = 4 } }, 1));
}
