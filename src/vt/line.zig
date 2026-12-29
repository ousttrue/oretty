//! 1行分のセル。
//!
//! 文字の属性（Pen）は大きいので、行ごとの表に置き、セルは番号だけを持つ。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Pen = @import("core.zig").Pen;
const max_cluster = @import("state.zig").max_cluster;

pub const Cell = packed struct(u64) {
    /// 0 は空白。消したままか、まだ何も書いていない
    char: u21 = 0,
    kind: Kind = .narrow,
    /// 結合文字が extras にある
    extra: bool = false,
    /// 0 は既定の属性。n は styles[n - 1]
    style: u16 = 0,
    _: u24 = 0,

    /// tail は全角文字の右半分
    pub const Kind = enum(u2) { narrow, wide, tail };

    fn eql(a: Cell, b: Cell) bool {
        return @as(u64, @bitCast(a)) == @as(u64, @bitCast(b));
    }
};

pub const Extra = struct {
    col: u16,
    len: u8,
    /// 2文字目以降
    text: [max_cluster - 1]u21,
};

/// シェルが付けた目印（OSC 133）。1行にいくつも付くことがある
pub const Marks = packed struct {
    prompt: bool = false,
    input: bool = false,
    output: bool = false,

    pub fn with(a: Marks, b: Marks) Marks {
        return .{ .prompt = a.prompt or b.prompt, .input = a.input or b.input, .output = a.output or b.output };
    }
};

/// 表示とコピーのための読み取り専用の行。Grid を変えるまで有効
pub const Line = struct {
    cells: []const Cell,
    styles: []const Pen,
    extras: []const Extra,
    /// 次の行へ続いている
    wrapped: bool,
    marks: Marks = .{},

    pub const View = struct {
        /// 0 は空白
        char: u21 = 0,
        /// 重ねる文字
        rest: []const u21 = &.{},
        pen: Pen = .{},
        /// 0 は全角文字の右半分
        width: u2 = 1,
    };

    /// 記録のない桁は、既定の空白とみなす
    pub fn get(self: Line, col: usize) View {
        if (col >= self.cells.len) return .{};
        const cell = self.cells[col];
        const pen: Pen = if (cell.style == 0) .{} else self.styles[cell.style - 1];
        switch (cell.kind) {
            .tail => return .{ .pen = pen, .width = 0 },
            // 画面の幅を縮めて、右半分が隠れている
            .wide => if (col + 1 >= self.cells.len) return .{ .pen = pen },
            .narrow => {},
        }
        return .{
            .char = cell.char,
            .rest = if (cell.extra) self.rest(col) else &.{},
            .pen = pen,
            .width = if (cell.kind == .wide) 2 else 1,
        };
    }

    fn rest(self: Line, col: usize) []const u21 {
        for (self.extras) |*e| if (e.col == col) return e.text[0..e.len];
        return &.{};
    }

    /// 履歴に積むための写し。行末の空白は省く
    pub fn dupe(self: Line, gpa: Allocator) Allocator.Error!Line {
        var len = self.cells.len;
        while (len > 0 and self.cells[len - 1].eql(.{})) len -= 1;
        const cells = try gpa.dupe(Cell, self.cells[0..len]);
        errdefer gpa.free(cells);
        const styles = try gpa.dupe(Pen, self.styles);
        errdefer gpa.free(styles);
        const extras = try gpa.dupe(Extra, self.extras);
        return .{ .cells = cells, .styles = styles, .extras = extras, .wrapped = self.wrapped, .marks = self.marks };
    }

    /// dupe で作ったものだけを渡す
    pub fn free(self: Line, gpa: Allocator) void {
        gpa.free(self.cells);
        gpa.free(self.styles);
        gpa.free(self.extras);
    }
};

/// 画面にある、書き換えられる行。
///
/// 画面の幅を縮めても、はみ出したセルは残す。広げると、また見える。
/// メモリが足りないときは、属性や結合文字を諦め、文字は残す。
pub const Row = struct {
    cells: []Cell = &.{},
    styles: std.ArrayList(Pen) = .empty,
    extras: std.ArrayList(Extra) = .empty,
    wrapped: bool = false,
    marks: Marks = .{},

    pub fn deinit(self: *Row, gpa: Allocator) void {
        gpa.free(self.cells);
        self.styles.deinit(gpa);
        self.extras.deinit(gpa);
        self.* = undefined;
    }

    /// 少なくとも cols 桁にする
    pub fn ensure(self: *Row, gpa: Allocator, cols: u16) Allocator.Error!void {
        const old = self.cells.len;
        if (old >= cols) return;
        self.cells = try gpa.realloc(self.cells, cols);
        @memset(self.cells[old..], .{});
    }

    pub fn line(self: *const Row, cols: u16) Line {
        return .{
            .cells = self.cells[0..@min(cols, self.cells.len)],
            .styles = self.styles.items,
            .extras = self.extras.items,
            .wrapped = self.wrapped,
            .marks = self.marks,
        };
    }

    /// 行全体を空白にする
    pub fn clear(self: *Row, gpa: Allocator, pen: Pen) void {
        self.styles.clearRetainingCapacity();
        self.extras.clearRetainingCapacity();
        self.wrapped = false;
        self.marks = .{};
        @memset(self.cells, self.blank(gpa, pen));
    }

    fn blank(self: *Row, gpa: Allocator, pen: Pen) Cell {
        // 空白に残すのは背景色だけ
        return .{ .style = self.styleIndex(gpa, .{ .bg = pen.bg }) };
    }

    pub fn put(self: *Row, gpa: Allocator, col: u16, text: []const u21, width: u2, pen: Pen) void {
        const end = @as(usize, col) + width;
        if (text.len == 0 or width == 0 or end > self.cells.len) return;
        self.splitWide(col);
        self.splitWide(end);
        self.dropExtras(col, end);
        const style = self.styleIndex(gpa, pen);
        self.cells[col] = .{ .char = text[0], .style = style, .kind = if (width == 2) .wide else .narrow };
        if (width == 2) self.cells[col + 1] = .{ .kind = .tail, .style = style };
        if (text.len > 1) {
            var extra: Extra = .{ .col = col, .len = @intCast(@min(text.len, max_cluster) - 1), .text = undefined };
            @memcpy(extra.text[0..extra.len], text[1..][0..extra.len]);
            if (self.extras.append(gpa, extra)) |_| {
                self.cells[col].extra = true;
            } else |_| {}
        }
    }

    /// 別の行の from から to の手前までを、まだ何も書いていない所へ写す。割れた全角文字は空白にする
    pub fn copy(self: *Row, gpa: Allocator, col: u16, source: Line, from: usize, to: usize) void {
        const stop = @min(to, source.cells.len);
        // 同じ属性が続くことが多い
        var last_style: u16 = 0;
        var style: u16 = 0;
        for (from..stop) |i| {
            var cell = source.cells[i];
            if (cell.style != last_style) {
                last_style = cell.style;
                style = if (cell.style == 0) 0 else self.styleIndex(gpa, source.styles[cell.style - 1]);
            }
            cell.style = style;
            const at = col + i - from;
            const split = switch (cell.kind) {
                .narrow => false,
                .wide => i + 1 >= stop,
                .tail => i == from,
            };
            if (split) cell = .{ .style = style };
            if (cell.extra) {
                const rest = source.rest(i);
                var extra: Extra = .{ .col = @intCast(at), .len = @intCast(rest.len), .text = undefined };
                @memcpy(extra.text[0..rest.len], rest);
                self.extras.append(gpa, extra) catch {
                    cell.extra = false;
                };
            }
            self.cells[at] = cell;
        }
    }

    pub fn erase(self: *Row, gpa: Allocator, left: u16, right: u16, pen: Pen, selective: bool) void {
        if (left >= right or right > self.cells.len) return;
        self.splitWide(left);
        self.splitWide(right);
        const cell = self.blank(gpa, pen);
        for (left..right) |col| {
            if (selective) {
                const style = self.cells[col].style;
                if (style != 0 and self.styles.items[style - 1].protected) continue;
            }
            if (self.cells[col].extra) self.dropExtras(col, col + 1);
            self.cells[col] = cell;
        }
    }

    /// 範囲の中身を左へ動かす。負なら右。空いた所は消す
    pub fn shift(self: *Row, gpa: Allocator, left: u16, right: u16, amount: i32, pen: Pen) void {
        if (left >= right or right > self.cells.len) return;
        const n: u16 = @intCast(@min(@abs(amount), right - left));
        if (n == 0) return;
        const to_left = amount > 0;
        // 動かすと切り離される全角文字を、先に消す
        self.splitWide(left);
        self.splitWide(right);
        self.splitWide(if (to_left) left + n else right - n);
        if (to_left) self.dropExtras(left, left + n) else self.dropExtras(right - n, right);
        for (self.extras.items) |*e| {
            if (e.col >= left and e.col < right) e.col = if (to_left) e.col - n else e.col + n;
        }
        const cells = self.cells[left..right];
        const kept = cells.len - n;
        if (to_left) {
            @memmove(cells[0..kept], cells[n..]);
            @memset(cells[kept..], self.blank(gpa, pen));
        } else {
            @memmove(cells[n..], cells[0..kept]);
            @memset(cells[0..n], self.blank(gpa, pen));
        }
    }

    /// col の左で全角文字が割れるなら、その文字を空白にする
    fn splitWide(self: *Row, col: usize) void {
        if (col == 0 or col >= self.cells.len or self.cells[col].kind != .tail) return;
        self.dropExtras(col - 1, col);
        self.cells[col - 1] = .{ .style = self.cells[col - 1].style };
        self.cells[col] = .{ .style = self.cells[col].style };
    }

    fn dropExtras(self: *Row, left: usize, right: usize) void {
        var i = self.extras.items.len;
        while (i > 0) {
            i -= 1;
            const col = self.extras.items[i].col;
            if (col >= left and col < right) _ = self.extras.swapRemove(i);
        }
    }

    fn styleIndex(self: *Row, gpa: Allocator, pen: Pen) u16 {
        if (std.meta.eql(pen, Pen{})) return 0;
        // 同じ属性が続くことが多いので、新しい方から少しだけ探す
        var i = self.styles.items.len;
        const stop = i -| 8;
        while (i > stop) : (i -= 1) {
            if (std.meta.eql(self.styles.items[i - 1], pen)) return @intCast(i);
        }
        // 書き換えが続いても、表が伸び続けないようにする
        if (self.styles.items.len >= self.cells.len * 2 + 16) self.compactStyles(gpa) catch return 0;
        self.styles.append(gpa, pen) catch return 0;
        return @intCast(self.styles.items.len);
    }

    /// 使っていない属性を捨てる
    fn compactStyles(self: *Row, gpa: Allocator) Allocator.Error!void {
        const map = try gpa.alloc(u16, self.styles.items.len);
        defer gpa.free(map);
        @memset(map, 0);
        for (self.cells) |c| if (c.style != 0) {
            map[c.style - 1] = 1;
        };
        var used: u16 = 0;
        for (map, 0..) |*m, i| if (m.* != 0) {
            self.styles.items[used] = self.styles.items[i];
            used += 1;
            m.* = used;
        };
        self.styles.shrinkRetainingCapacity(used);
        for (self.cells) |*c| if (c.style != 0) {
            c.style = map[c.style - 1];
        };
    }
};
