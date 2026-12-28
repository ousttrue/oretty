//! 画面の中身。通常画面、代替画面、スクロールバックを持つ。
//!
//! 行には、増え続ける通し番号が付く。画面の上へ流れ出ても、番号は変わらない。
//! 画像や選択範囲は、この番号か Mark で位置を持つ。
//!
//! メモリが足りないときは、履歴や属性を諦めて動き続ける。

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core.zig");
const line_mod = @import("line.zig");
pub const Line = line_mod.Line;
const Row = line_mod.Row;

/// line は行の通し番号
pub const Place = struct {
    line: u64,
    col: u16,

    pub fn before(a: Place, b: Place) bool {
        return a.line < b.line or (a.line == b.line and a.col < b.col);
    }
};

/// 中身と一緒に動く目印の番号
pub const MarkId = enum(u32) { _ };

const Mark = union(enum) {
    /// 番号が空いている
    free,
    /// 指していた行がなくなった
    lost,
    live: struct { alternate: bool, place: Place },
};

const Screen = struct {
    rows: []Row = &.{},
    /// 一番上の行の通し番号
    base: u64 = 0,

    fn deinit(self: *Screen, gpa: Allocator) void {
        for (self.rows) |*row| row.deinit(gpa);
        gpa.free(self.rows);
    }

    /// 足りない分を先に確保する。失敗しても、見た目は変わらない
    fn grow(self: *Screen, gpa: Allocator, size: core.Size) Allocator.Error!void {
        for (self.rows) |*row| try row.ensure(gpa, size.cols);
        const old = self.rows.len;
        if (old >= size.rows) return;
        const added = try gpa.alloc(Row, size.rows - old);
        defer gpa.free(added);
        @memset(added, .{});
        errdefer for (added) |*row| row.deinit(gpa);
        for (added) |*row| try row.ensure(gpa, size.cols);
        self.rows = try gpa.realloc(self.rows, size.rows);
        @memcpy(self.rows[old..], added);
    }
};

pub const Grid = struct {
    gpa: Allocator,
    size: core.Size,
    primary: Screen = .{},
    alternate: Screen = .{},
    alternate_active: bool = false,
    /// 通常画面から上へ流れ出た行。古い順
    history: std.Deque(Line) = .empty,
    max_history: usize,
    pen: core.Pen = .{},
    marks: std.ArrayList(Mark) = .empty,
    /// 中身が変わるたびに増える。描き直しの判断に使う
    revision: u64 = 0,

    pub fn init(gpa: Allocator, size: core.Size, max_history: usize) Allocator.Error!Grid {
        std.debug.assert(size.cols >= 1 and size.rows >= 1);
        var self: Grid = .{ .gpa = gpa, .size = size, .max_history = max_history };
        errdefer self.deinit();
        try self.primary.grow(gpa, size);
        try self.alternate.grow(gpa, size);
        return self;
    }

    pub fn deinit(self: *Grid) void {
        self.primary.deinit(self.gpa);
        self.alternate.deinit(self.gpa);
        self.clearHistory();
        self.history.deinit(self.gpa);
        self.marks.deinit(self.gpa);
        self.* = undefined;
    }

    /// 画面に関わる通知を反映する。返事、ベル、タイトルなどは無視する
    pub fn apply(self: *Grid, event: core.Event) void {
        switch (event) {
            .put => |p| self.put(p.pos, p.text, p.width),
            .wrap => |row| if (row < self.size.rows) {
                self.active().rows[row].wrapped = true;
            },
            .scroll => |s| self.scroll(s.rect, s.up, s.left),
            .erase => |e| self.erase(e.rect, e.selective),
            .clear_scrollback => self.clearHistory(),
            .pen => |pen| {
                self.pen = pen;
                return;
            },
            .prop => |prop| switch (prop) {
                .alt_screen => |on| {
                    self.alternate_active = on;
                    // 代替画面は毎回新しく始まる
                    if (on) self.loseMarks(true, 0, std.math.maxInt(u64));
                },
                else => return,
            },
            .resize => |r| self.resize(r.size, r.up_primary, r.up_alternate),
            .bell, .reply => return,
        }
        self.revision +%= 1;
    }

    fn active(self: *Grid) *Screen {
        return if (self.alternate_active) &self.alternate else &self.primary;
    }

    // ---- 読み取り ----

    /// 画面の一番上の行の番号
    pub fn firstVisible(self: *const Grid) u64 {
        return if (self.alternate_active) self.alternate.base else self.primary.base;
    }

    /// 読める一番古い行の番号。代替画面では履歴を見せない
    pub fn oldest(self: *const Grid) u64 {
        return if (self.alternate_active) self.alternate.base else self.primary.base - self.history.len;
    }

    /// 最後の行の次の番号
    pub fn end(self: *const Grid) u64 {
        return self.firstVisible() + self.size.rows;
    }

    /// 表示中の画面と履歴の行。なければ null
    pub fn line(self: *const Grid, number: u64) ?Line {
        if (number < self.oldest() or number >= self.end()) return null;
        const first = self.firstVisible();
        if (number >= first) {
            const screen = if (self.alternate_active) &self.alternate else &self.primary;
            return screen.rows[@intCast(number - first)].line(self.size.cols);
        }
        var l = self.history.at(@intCast(number - self.oldest()));
        l.cells = l.cells[0..@min(l.cells.len, self.size.cols)];
        return l;
    }

    /// from から to の手前までの文字。折り返した行はつなぎ、行末の空白は省く。
    /// 結果は呼び出し側が解放する
    pub fn textAlloc(self: *const Grid, gpa: Allocator, from: Place, to: Place) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        var number = @max(from.line, self.oldest());
        const last = @min(to.line, self.end() - 1);
        while (number <= last) : (number += 1) {
            const l = self.line(number).?;
            var col: usize = if (number == from.line) from.col else 0;
            // 全角文字の右半分から始まるなら、その文字も含める
            if (col > 0 and l.get(col).width == 0) col -= 1;
            const stop: usize = if (number == to.line) @min(to.col, self.size.cols) else self.size.cols;
            const start = out.items.len;
            var used = start;
            while (col < stop) : (col += 1) {
                const view = l.get(col);
                if (view.width == 0) continue;
                try appendChar(gpa, &out, if (view.char == 0) ' ' else view.char);
                for (view.rest) |c| try appendChar(gpa, &out, c);
                // 続く行では、入力された空白を残す。全角を次の行へ送って空いた桁は除く
                if (if (l.wrapped) view.char != 0 else view.char != 0 and view.char != ' ') used = out.items.len;
            }
            if (!l.wrapped or number < last) out.shrinkRetainingCapacity(used);
            if (!l.wrapped and number < last) try out.append(gpa, '\n');
        }
        return out.toOwnedSlice(gpa);
    }

    fn appendChar(gpa: Allocator, out: *std.ArrayList(u8), c: u21) Allocator.Error!void {
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(c, &buf) catch return;
        try out.appendSlice(gpa, buf[0..len]);
    }

    // ---- 目印 ----

    /// 表示中の画面の位置に、目印を置く
    pub fn addMark(self: *Grid, place: Place) Allocator.Error!MarkId {
        const mark: Mark = .{ .live = .{ .alternate = self.alternate_active, .place = place } };
        for (self.marks.items, 0..) |*m, i| if (m.* == .free) {
            m.* = mark;
            return @fromBackingInt(@intCast(i));
        };
        try self.marks.append(self.gpa, mark);
        return @fromBackingInt(@intCast(self.marks.items.len - 1));
    }

    pub fn removeMark(self: *Grid, id: MarkId) void {
        self.marks.items[@backingInt(id)] = .free;
    }

    /// 今の位置。行がなくなったか、もう一方の画面にあるなら null
    pub fn markPlace(self: *const Grid, id: MarkId) ?Place {
        const m = switch (self.marks.items[@backingInt(id)]) {
            .live => |live| live,
            else => return null,
        };
        if (m.alternate != self.alternate_active or m.place.line < self.oldest()) return null;
        return m.place;
    }

    /// 行番号が first 以上 last 未満の目印を失効させる
    fn loseMarks(self: *Grid, alternate: bool, first: u64, last: u64) void {
        for (self.marks.items) |*m| switch (m.*) {
            .live => |live| if (live.alternate == alternate and live.place.line >= first and live.place.line < last) {
                m.* = .lost;
            },
            else => {},
        };
    }

    // ---- 書き換え ----

    fn put(self: *Grid, pos: core.Pos, text: []const u21, width: u2) void {
        if (pos.row >= self.size.rows or @as(u32, pos.col) + width > self.size.cols) return;
        const row = &self.active().rows[pos.row];
        row.put(self.gpa, pos.col, text, width, self.pen);
        if (pos.col + width == self.size.cols) row.wrapped = false;
    }

    fn valid(self: *const Grid, r: core.Rect) bool {
        return r.top < r.bottom and r.bottom <= self.size.rows and r.left < r.right and r.right <= self.size.cols;
    }

    /// 右端まで消すときは、幅を縮めて隠れている分も消す
    fn rightEdge(self: *const Grid, row: *const Row, right: u16) u16 {
        return if (right == self.size.cols) @intCast(row.cells.len) else right;
    }

    fn erase(self: *Grid, r: core.Rect, selective: bool) void {
        if (!self.valid(r)) return;
        for (self.active().rows[r.top..r.bottom]) |*row| {
            const right = self.rightEdge(row, r.right);
            if (r.left == 0 and right == row.cells.len and !selective) {
                row.clear(self.gpa, self.pen);
            } else {
                row.erase(self.gpa, r.left, right, self.pen, selective);
                if (r.right == self.size.cols) row.wrapped = false;
            }
        }
    }

    fn scroll(self: *Grid, r: core.Rect, up: i32, left: i32) void {
        if (!self.valid(r)) return;
        if (left != 0) self.scrollCells(r, left);
        // 行の一部だけを上下に動かす操作はない
        if (up == 0 or r.left != 0 or r.right != self.size.cols) return;
        const n: u16 = @intCast(@min(@abs(up), r.bottom - r.top));
        if (up > 0) self.scrollUp(self.active(), r.top, r.bottom, n) else self.scrollDown(r.top, r.bottom, n);
    }

    fn scrollCells(self: *Grid, r: core.Rect, left: i32) void {
        const screen = self.active();
        for (screen.rows[r.top..r.bottom]) |*row| {
            // 隠れている分は、見えている中身とつながらなくなるので消す
            if (r.right == self.size.cols) {
                row.erase(self.gpa, self.size.cols, @intCast(row.cells.len), .{}, false);
                row.wrapped = false;
            }
            row.shift(self.gpa, r.left, r.right, left, self.pen);
        }
        for (self.marks.items) |*m| switch (m.*) {
            .live => |*live| {
                const p = &live.place;
                if (live.alternate != self.alternate_active) continue;
                if (p.line < screen.base + r.top or p.line >= screen.base + r.bottom) continue;
                if (p.col < r.left or p.col >= r.right) continue;
                const col = @as(i64, p.col) - left;
                if (col < r.left or col >= r.right) m.* = .lost else p.col = @intCast(col);
            },
            else => {},
        };
    }

    fn scrollUp(self: *Grid, screen: *Screen, top: u16, bottom: u16, n: u16) void {
        const alternate = screen == &self.alternate;
        const rows = screen.rows[top..bottom];
        if (top == 0) {
            // 流れ出る行と範囲の中の行は、番号が変わらない。範囲より下の行だけが変わる
            if (alternate) {
                self.loseMarks(true, 0, screen.base + n);
            } else for (rows[0..n]) |*row| self.pushHistory(row);
            self.moveMarks(alternate, screen.base + bottom, std.math.maxInt(u64), n);
            screen.base += n;
        } else {
            screen.rows[top - 1].wrapped = false;
            self.loseMarks(alternate, screen.base + top, screen.base + top + n);
            self.moveMarks(alternate, screen.base + top, screen.base + bottom, -@as(i64, n));
        }
        std.mem.rotate(Row, rows, n);
        for (rows[rows.len - n ..]) |*row| row.clear(self.gpa, self.pen);
    }

    fn scrollDown(self: *Grid, top: u16, bottom: u16, n: u16) void {
        const screen = self.active();
        const rows = screen.rows[top..bottom];
        self.loseMarks(self.alternate_active, screen.base + bottom - n, screen.base + bottom);
        self.moveMarks(self.alternate_active, screen.base + top, screen.base + bottom, n);
        std.mem.rotate(Row, rows, rows.len - n);
        for (rows[0..n]) |*row| row.clear(self.gpa, self.pen);
        rows[rows.len - 1].wrapped = false;
        if (top > 0) {
            screen.rows[top - 1].wrapped = false;
        } else if (!self.alternate_active) {
            if (self.history.backPtr()) |last| last.wrapped = false;
        }
    }

    fn moveMarks(self: *Grid, alternate: bool, first: u64, last: u64, by: i64) void {
        for (self.marks.items) |*m| switch (m.*) {
            .live => |*live| if (live.alternate == alternate and live.place.line >= first and live.place.line < last) {
                live.place.line = @intCast(@as(i64, @intCast(live.place.line)) + by);
            },
            else => {},
        };
    }

    /// 呼んだ後で base を1つ進めること
    fn pushHistory(self: *Grid, row: *const Row) void {
        if (self.max_history == 0) return;
        if (self.history.len == self.max_history) self.history.popFront().?.free(self.gpa);
        const l = row.line(self.size.cols).dupe(self.gpa) catch return self.clearHistory();
        self.history.pushBack(self.gpa, l) catch {
            // 番号を連続させるため、古い分もまとめて諦める
            l.free(self.gpa);
            self.clearHistory();
        };
    }

    fn clearHistory(self: *Grid) void {
        while (self.history.popFront()) |l| l.free(self.gpa);
    }

    fn resize(self: *Grid, size: core.Size, up_primary: u16, up_alternate: u16) void {
        if (size.cols == 0 or size.rows == 0) return;
        // 失敗したら元の大きさのまま続ける。はみ出す通知は、受け取るときに捨てる
        // 片方だけ広がることもあるので、今の幅より狭い行は作らない
        const room: core.Size = .{ .cols = @max(size.cols, self.size.cols), .rows = size.rows };
        self.primary.grow(self.gpa, room) catch return;
        self.alternate.grow(self.gpa, room) catch return;
        const old_rows = self.size.rows;
        self.shrink(&self.primary, old_rows, size.rows, up_primary);
        self.shrink(&self.alternate, old_rows, size.rows, up_alternate);
        self.size = size;
    }

    fn shrink(self: *Grid, screen: *Screen, old: u16, new: u16, up: u16) void {
        const pen = self.pen;
        self.pen = .{};
        defer self.pen = pen;
        if (up > 0) self.scrollUp(screen, 0, old, @min(up, old));
        if (new < old) self.loseMarks(screen == &self.alternate, screen.base + new, std.math.maxInt(u64));
        // 見えなくなる行は、次に広げたときに空になっているようにする
        for (screen.rows[@min(new, old)..]) |*row| row.clear(self.gpa, .{});
    }
};
