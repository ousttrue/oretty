//! コピーモード。キーボードで画面と履歴を動き、選んでコピーする。動きとキーは tmux の vi 風の設定に合わせる。
//! 選択は `Pane.selection` に写すので、描画とコピーはマウスで選んだときと同じ。

const std = @import("std");
const grid_mod = @import("../vt/grid.zig");
const Grid = grid_mod.Grid;
const Place = grid_mod.Place;
const selection = @import("selection.zig");
const Query = @import("search.zig").Query;
const Action = @import("action.zig").Action;
const Composer = @import("composer.zig").Composer;
const Pane = @import("pane.zig").Pane;
const prompts = @import("prompts.zig");

pub const Select = enum { none, char, line, block };

/// 続けるか、出るか、選んだものをコピーして出るか、カーソルの所の URL を開くか
pub const After = enum { stay, close, copy, open_url };

pub const CopyMode = struct {
    mark: grid_mod.MarkId,
    /// 上下に動くときに保つ桁
    want: u16,
    select: Select = .none,
    /// マウスで引いたときの種類。char か block で、最後に使ったものを引き継ぐ
    kind: Select = .char,
    /// 選択を始めた所。`select` が none なら null
    anchor: ?grid_mod.MarkId = null,
    field: ?Field = null,
    /// 最後に探したもの。見えているものに色を付ける
    query: Query = .{},
    older: bool = true,
    /// 検索の結果。次に動くまで見せる
    notice: Notice = .none,

    pub const Notice = enum { none, missing, oldest, newest, no_url, no_prompt, no_output };

    /// 検索の欄
    pub const Field = struct {
        composer: Composer,
        /// 探し始める所。取り消すと戻る
        origin: Place,
        top: ?u64,
        previous: Query,
        /// 検索の近道から入った。取り消すとコピーモードも出る
        shortcut: bool,
    };

    /// メモリが足りなければ null
    pub fn init(pane: *Pane) ?CopyMode {
        const grid = &pane.grid;
        const pos = pane.vt.cursor();
        const place: Place = if (pane.top == null)
            .{ .line = grid.firstVisible() + pos.row, .col = @min(pos.col, grid.size.cols - 1) }
        else
            .{ .line = pane.visibleTop() + grid.size.rows - 1, .col = 0 };
        return start(pane, place);
    }

    fn start(pane: *Pane, place: Place) ?CopyMode {
        const mark = pane.grid.addMark(headOf(&pane.grid, place)) catch return null;
        pane.clearSelection();
        pane.hold(true);
        return .{ .mark = mark, .want = place.col };
    }

    /// 最新の行へ戻る
    pub fn deinit(self: *CopyMode, pane: *Pane) void {
        self.closeField();
        if (self.anchor) |a| pane.grid.removeMark(a);
        pane.grid.removeMark(self.mark);
        pane.clearSelection();
        pane.hold(false);
        pane.scrollTo(null);
    }

    /// カーソルの位置。行が消えたか、通常画面と代替画面が切り替わっていれば null。null なら出ること
    pub fn cursor(self: *const CopyMode, pane: *const Pane) ?Place {
        return pane.grid.markPlace(self.mark);
    }

    /// `copy_mode.*` の操作
    pub fn perform(self: *CopyMode, pane: *Pane, action: Action) After {
        const grid = &pane.grid;
        const at = self.cursor(pane) orelse return .close;
        self.notice = .none;
        const half: i64 = @max(1, grid.size.rows / 2);
        // 1画面送っても、前の行が2行残る
        const whole: i64 = @max(1, grid.size.rows -| 2);
        switch (action) {
            .@"copy_mode.close" => return .close,
            .@"copy_mode.cancel" => {
                if (self.select == .none) return .close;
                self.setSelect(pane, .none);
            },
            .@"copy_mode.copy" => return if (self.select == .none) .close else .copy,
            .@"copy_mode.left" => self.moveTo(pane, .{ .line = at.line, .col = at.col -| 1 }),
            .@"copy_mode.right" => self.moveTo(pane, .{ .line = at.line, .col = at.col + widthAt(grid, at) }),
            .@"copy_mode.up" => self.vertical(pane, -1),
            .@"copy_mode.down" => self.vertical(pane, 1),
            .@"copy_mode.next_word" => self.moveTo(pane, nextWord(grid, at) orelse at),
            .@"copy_mode.previous_word" => self.moveTo(pane, previousWord(grid, at) orelse at),
            .@"copy_mode.word_end" => self.moveTo(pane, wordEnd(grid, at) orelse at),
            .@"copy_mode.line_start" => self.moveTo(pane, .{ .line = at.line, .col = 0 }),
            .@"copy_mode.first_char" => self.moveTo(pane, .{ .line = at.line, .col = firstChar(grid, at.line) }),
            .@"copy_mode.line_end" => {
                self.moveTo(pane, .{ .line = at.line, .col = lastCol(grid, at.line) });
                // 上下に動いても、行末に付いていく
                self.want = grid.size.cols;
            },
            .@"copy_mode.top" => self.moveTo(pane, .{ .line = grid.oldest(), .col = 0 }),
            .@"copy_mode.bottom" => self.moveTo(pane, .{ .line = lastLine(grid), .col = 0 }),
            .@"copy_mode.screen_top" => self.toRow(pane, 0),
            .@"copy_mode.screen_middle" => self.toRow(pane, grid.size.rows / 2),
            .@"copy_mode.screen_bottom" => self.toRow(pane, grid.size.rows - 1),
            .@"copy_mode.half_page_up" => self.page(pane, -half),
            .@"copy_mode.half_page_down" => self.page(pane, half),
            .@"copy_mode.page_up" => self.page(pane, -whole),
            .@"copy_mode.page_down" => self.page(pane, whole),
            .@"copy_mode.scroll_up" => self.scroll(pane, -1),
            .@"copy_mode.scroll_down" => self.scroll(pane, 1),
            .@"copy_mode.select" => self.toggle(pane, .char),
            .@"copy_mode.select_line" => self.toggle(pane, .line),
            .@"copy_mode.select_block" => self.toggle(pane, .block),
            .@"copy_mode.other_end" => if (self.anchor) |a| {
                const other = grid.markPlace(a) orelse return .stay;
                self.anchor = self.mark;
                self.mark = a;
                self.want = other.col;
                self.show(pane);
                self.sync(pane);
            },
            .@"copy_mode.search_backward" => self.openField(pane, true, false),
            .@"copy_mode.search_forward" => self.openField(pane, false, false),
            .@"copy_mode.search_next" => self.find(pane, self.older),
            .@"copy_mode.search_previous" => self.find(pane, !self.older),
            .@"copy_mode.previous_prompt" => self.toPrompt(pane, prompts.previous(grid, at.line)),
            .@"copy_mode.next_prompt" => self.toPrompt(pane, prompts.next(grid, at.line)),
            .@"copy_mode.select_output" => if (prompts.outputAt(grid, at.line)) |found| {
                self.selectLine(pane, .{ .line = found.last, .col = 0 });
                // 長い出力でも、始まりが見えるようにする
                self.moveTo(pane, .{ .line = found.first, .col = 0 });
            } else {
                self.notice = .no_output;
            },
            .@"copy_mode.open_url" => return .open_url,
            else => {},
        }
        return .stay;
    }

    // ---- 移動 ----

    /// 画面の外なら、見えるところまで送る
    pub fn moveTo(self: *CopyMode, pane: *Pane, place: Place) void {
        self.put(pane, place);
        self.want = (self.cursor(pane) orelse return).col;
    }

    /// 画面の外なら、一番上に見せる
    fn toPrompt(self: *CopyMode, pane: *Pane, line: ?u64) void {
        const number = line orelse {
            self.notice = .no_prompt;
            return;
        };
        const top = pane.visibleTop();
        if (number < top or number >= top + pane.grid.size.rows) pane.scrollTo(number);
        self.moveTo(pane, .{ .line = number, .col = 0 });
    }

    fn put(self: *CopyMode, pane: *Pane, place: Place) void {
        const grid = &pane.grid;
        const line = std.math.clamp(place.line, grid.oldest(), grid.end() - 1);
        // 矩形は、文字のない所にも伸ばせる
        const limit = if (self.select == .block) grid.size.cols - 1 else lastCol(grid, line);
        const to = headOf(grid, .{ .line = line, .col = @min(place.col, limit) });
        const mark = grid.addMark(to) catch return;
        grid.removeMark(self.mark);
        self.mark = mark;
        self.show(pane);
        self.sync(pane);
    }

    fn show(self: *const CopyMode, pane: *Pane) void {
        const line = (self.cursor(pane) orelse return).line;
        const top = pane.visibleTop();
        const rows = pane.grid.size.rows;
        if (line < top) pane.scrollTo(line) else if (line >= top + rows) pane.scrollTo(line - rows + 1);
        pane.dirty = true;
    }

    fn vertical(self: *CopyMode, pane: *Pane, lines: i64) void {
        const at = self.cursor(pane) orelse return;
        self.put(pane, .{ .line = add(at.line, lines), .col = self.want });
    }

    fn page(self: *CopyMode, pane: *Pane, lines: i64) void {
        pane.scroll(lines);
        self.vertical(pane, lines);
    }

    /// 画面だけを送る。カーソルは、見えている範囲に収める
    pub fn scroll(self: *CopyMode, pane: *Pane, lines: i64) void {
        pane.scroll(lines);
        const at = self.cursor(pane) orelse return;
        const top = pane.visibleTop();
        const line = std.math.clamp(at.line, top, top + pane.grid.size.rows - 1);
        if (line != at.line) self.put(pane, .{ .line = line, .col = self.want });
    }

    fn toRow(self: *CopyMode, pane: *Pane, row: u16) void {
        self.moveTo(pane, .{ .line = pane.visibleTop() + row, .col = 0 });
    }

    // ---- 選択 ----

    fn toggle(self: *CopyMode, pane: *Pane, select: Select) void {
        if (select != .line) self.kind = select;
        self.setSelect(pane, if (self.select == select) .none else select);
    }

    /// 札を押したとき。文字と矩形を切り替える。行からは文字にする
    pub fn cycle(self: *CopyMode, pane: *Pane) void {
        self.kind = switch (self.select) {
            .none => self.kind,
            .char => .block,
            .block, .line => .char,
        };
        self.setSelect(pane, self.kind);
        // 矩形なら、文字のない所で離した位置まで伸ばす
        const at = self.cursor(pane) orelse return;
        self.put(pane, .{ .line = at.line, .col = self.want });
    }

    /// マウスで from から to まで引いている
    pub fn drag(self: *CopyMode, pane: *Pane, from: Place, to: Place) void {
        if (self.select == .none) {
            self.anchor = pane.grid.addMark(headOf(&pane.grid, from)) catch return;
            self.select = self.kind;
        }
        self.put(pane, to);
        self.want = to.col;
    }

    pub fn setSelect(self: *CopyMode, pane: *Pane, select: Select) void {
        if (select == .none) {
            if (self.anchor) |a| pane.grid.removeMark(a);
            self.anchor = null;
        } else if (self.anchor == null) {
            self.anchor = pane.grid.addMark(self.cursor(pane) orelse return) catch return;
        }
        self.select = select;
        self.sync(pane);
    }

    /// ダブルクリックした単語から、to の単語までを選ぶ。逆に引いても、最初の単語を含む
    pub fn dragWord(self: *CopyMode, pane: *Pane, from: Place, to: Place) void {
        const a = selection.wordAt(&pane.grid, from);
        const b = selection.wordAt(&pane.grid, to);
        const back = b.from.before(a.from);
        self.setSelect(pane, .none);
        self.anchor = pane.grid.addMark(headOf(&pane.grid, if (back) lastOf(a) else a.from)) catch return;
        self.select = .char;
        self.moveTo(pane, if (back) b.from else lastOf(b));
    }

    fn lastOf(r: selection.Range) Place {
        return .{ .line = r.to.line, .col = r.to.col - 1 };
    }

    /// トリプルクリックした行を選ぶ
    pub fn selectLine(self: *CopyMode, pane: *Pane, place: Place) void {
        self.setSelect(pane, .none);
        self.moveTo(pane, place);
        self.setSelect(pane, .line);
    }

    /// 選択範囲を、始めた所からカーソルまでにする
    fn sync(self: *CopyMode, pane: *Pane) void {
        const from = pane.grid.markPlace(self.anchor orelse return pane.clearSelection()) orelse {
            // 始めた行が履歴から消えた
            self.setSelect(pane, .none);
            return;
        };
        const to = self.cursor(pane) orelse return;
        pane.select(from, switch (self.select) {
            .none => unreachable,
            .char => .cell,
            .line => .line,
            .block => .block,
        });
        pane.extendSelection(to);
    }

    // ---- 検索 ----

    pub fn openField(self: *CopyMode, pane: *const Pane, older: bool, shortcut: bool) void {
        const origin = self.cursor(pane) orelse return;
        self.closeField();
        var composer: Composer = .init(pane.gpa, pane.skk.env);
        composer.line = .{};
        self.field = .{ .composer = composer, .origin = origin, .top = pane.top, .previous = self.query, .shortcut = shortcut };
        self.older = older;
        self.notice = .none;
    }

    fn closeField(self: *CopyMode) void {
        if (self.field) |*f| f.composer.deinit();
        self.field = null;
    }

    pub fn prompt(self: *const CopyMode) []const u8 {
        if (self.notice == .missing) return if (self.older) "検索 ↑（見つかりません）: " else "検索 ↓（見つかりません）: ";
        return if (self.older) "検索 ↑: " else "検索 ↓: ";
    }

    /// 欄が変わっていれば、始めた所から探し直す
    pub fn update(self: *CopyMode, pane: *Pane) void {
        const f = if (self.field) |*f| f else return;
        const query: Query = .init(f.composer.line.?.text.items);
        if (query.eql(&self.query)) return;
        self.query = query;
        self.restore(pane);
        self.notice = .none;
        if (query.len > 0) self.find(pane, self.older);
        if (self.notice != .none) self.notice = .missing;
    }

    fn restore(self: *CopyMode, pane: *Pane) void {
        const f = if (self.field) |*f| f else return;
        pane.scrollTo(f.top);
        self.moveTo(pane, f.origin);
    }

    /// 欄を閉じ、見つけた所に残る。空なら、前に探したものの次へ
    pub fn accept(self: *CopyMode, pane: *Pane) void {
        const f = if (self.field) |*f| f else return;
        const empty = f.composer.line.?.text.items.len == 0;
        if (empty) self.query = f.previous;
        self.closeField();
        if (empty) self.find(pane, self.older);
    }

    /// 欄を閉じ、始めた所に戻る
    pub fn cancel(self: *CopyMode, pane: *Pane) After {
        const f = if (self.field) |*f| f else return .stay;
        const shortcut = f.shortcut;
        self.query = f.previous;
        self.restore(pane);
        self.closeField();
        self.notice = .none;
        return if (shortcut) .close else .stay;
    }

    fn find(self: *CopyMode, pane: *Pane, older: bool) void {
        const at = self.cursor(pane) orelse return;
        if (self.query.len == 0) return;
        const grid = &pane.grid;
        const found = if (older)
            self.query.backward(grid, at)
        else
            self.query.forward(grid, .{ .line = at.line, .col = at.col + 1 }, grid.end());
        const r = found orelse {
            self.notice = if (older) .oldest else .newest;
            return;
        };
        // 画面の外で見つけたら、前後も見えるようにする
        const top = pane.visibleTop();
        const rows = grid.size.rows;
        if (r.from.line < top or r.to.line >= top + rows) pane.scrollTo(r.from.line -| rows / 2);
        self.moveTo(pane, r.from);
    }
};

// ---- 位置の計算 ----

fn add(line: u64, lines: i64) u64 {
    return if (lines < 0) line -| @abs(lines) else line +| @abs(lines);
}

/// 全角文字の右半分なら、左半分
fn headOf(grid: *const Grid, p: Place) Place {
    const line = grid.line(p.line) orelse return p;
    return if (p.col > 0 and line.get(p.col).width == 0) .{ .line = p.line, .col = p.col - 1 } else p;
}

fn widthAt(grid: *const Grid, p: Place) u16 {
    return if (grid.line(p.line)) |line| @max(1, line.get(p.col).width) else 1;
}

fn isBlank(char: u21) bool {
    return char == 0 or char == ' ';
}

/// 最後の文字の桁。空の行なら 0
fn lastCol(grid: *const Grid, number: u64) u16 {
    const line = grid.line(number) orelse return 0;
    var col = grid.size.cols;
    while (col > 0) {
        col -= 1;
        const view = line.get(col);
        if (view.width > 0 and !isBlank(view.char)) return col;
    }
    return 0;
}

fn firstChar(grid: *const Grid, number: u64) u16 {
    const line = grid.line(number) orelse return 0;
    for (0..grid.size.cols) |col| if (!isBlank(line.get(col).char)) return @intCast(col);
    return 0;
}

/// 文字のある最後の行
fn lastLine(grid: *const Grid) u64 {
    var number = grid.end() - 1;
    while (number > grid.oldest()) : (number -= 1) {
        if (lastCol(grid, number) > 0 or !isBlank(grid.line(number).?.get(0).char)) break;
    }
    return number;
}

/// 折り返していなくても、次の行へ進む
const Step = struct { place: Place, joined: bool };

fn after(grid: *const Grid, p: Place) ?Step {
    if (selection.next(grid, p)) |n| return .{ .place = n, .joined = true };
    return if (p.line + 1 < grid.end()) .{ .place = .{ .line = p.line + 1, .col = 0 }, .joined = false } else null;
}

fn before(grid: *const Grid, p: Place) ?Step {
    if (selection.previous(grid, p)) |n| return .{ .place = n, .joined = true };
    return if (p.line > grid.oldest()) .{ .place = .{ .line = p.line - 1, .col = grid.size.cols - 1 }, .joined = false } else null;
}

fn nextWord(grid: *const Grid, from: Place) ?Place {
    var class = selection.classAt(grid, from);
    var p = from;
    while (after(grid, p)) |step| {
        p = step.place;
        if (!step.joined) class = .space;
        const now = selection.classAt(grid, p);
        if (now != .space and now != class) return p;
        class = now;
    }
    return null;
}

fn wordEnd(grid: *const Grid, from: Place) ?Place {
    var p = (after(grid, .{ .line = from.line, .col = from.col + widthAt(grid, from) - 1 }) orelse return null).place;
    while (selection.classAt(grid, p) == .space) p = (after(grid, p) orelse return null).place;
    const class = selection.classAt(grid, p);
    while (after(grid, p)) |step| : (p = step.place) {
        if (!step.joined or selection.classAt(grid, step.place) != class) break;
    }
    return p;
}

fn previousWord(grid: *const Grid, from: Place) ?Place {
    var p = (before(grid, from) orelse return null).place;
    while (selection.classAt(grid, p) == .space) p = (before(grid, p) orelse return null).place;
    const class = selection.classAt(grid, p);
    while (before(grid, p)) |step| : (p = step.place) {
        if (!step.joined or selection.classAt(grid, step.place) != class) break;
    }
    return p;
}

// ---- テスト ----

const testing = std.testing;
const core = @import("../vt/core.zig");
const skk = @import("skk.zig");

/// シェルのないペイン
const Fixture = struct {
    pane: Pane,
    skk: skk.Skk,
    copy: CopyMode,

    fn init(self: *Fixture, cols: u16, rows: u16, text: []const u8) !void {
        const gpa = testing.allocator;
        const size: core.Size = .{ .cols = cols, .rows = rows };
        try self.skk.init(gpa, &.{}, null);
        self.pane = undefined;
        self.pane.gpa = gpa;
        self.pane.grid = try .init(gpa, size, 100);
        self.pane.vt = .init(gpa, .{ .size = size }, .{ .context = self, .send = receive });
        self.pane.skk = .init(gpa, &self.skk.env);
        self.pane.top = null;
        self.pane.held = false;
        self.pane.selection = null;
        self.pane.vt.write(text);
        self.copy = CopyMode.init(&self.pane).?;
    }

    fn deinit(self: *Fixture) void {
        self.copy.deinit(&self.pane);
        self.pane.skk.deinit();
        self.pane.vt.deinit();
        self.pane.grid.deinit();
        self.skk.deinit();
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Fixture = @ptrCast(@alignCast(context));
        self.pane.grid.apply(event);
    }

    /// 既定のキーで動かす
    fn press(self: *Fixture, keys: []const u8) !After {
        var result: After = .stay;
        for (keys) |key| result = self.copy.perform(&self.pane, switch (key) {
            'h' => .@"copy_mode.left",
            'j' => .@"copy_mode.down",
            'k' => .@"copy_mode.up",
            'l' => .@"copy_mode.right",
            'w' => .@"copy_mode.next_word",
            'b' => .@"copy_mode.previous_word",
            'e' => .@"copy_mode.word_end",
            '0' => .@"copy_mode.line_start",
            '^' => .@"copy_mode.first_char",
            '$' => .@"copy_mode.line_end",
            'g' => .@"copy_mode.top",
            'G' => .@"copy_mode.bottom",
            'H' => .@"copy_mode.screen_top",
            'L' => .@"copy_mode.screen_bottom",
            'K' => .@"copy_mode.scroll_up",
            'u' => .@"copy_mode.half_page_up",
            'd' => .@"copy_mode.half_page_down",
            's' => .@"copy_mode.select",
            'V' => .@"copy_mode.select_line",
            'v' => .@"copy_mode.select_block",
            'o' => .@"copy_mode.other_end",
            'n' => .@"copy_mode.search_next",
            'N' => .@"copy_mode.search_previous",
            '[' => .@"copy_mode.previous_prompt",
            ']' => .@"copy_mode.next_prompt",
            'O' => .@"copy_mode.select_output",
            'q' => .@"copy_mode.close",
            'x' => .@"copy_mode.cancel",
            'y' => .@"copy_mode.copy",
            else => return error.UnknownKey,
        });
        return result;
    }

    fn at(self: *Fixture, line: u64, col: u16) !void {
        try testing.expectEqual(Place{ .line = line, .col = col }, self.copy.cursor(&self.pane).?);
    }

    fn selected(self: *Fixture, expected: []const u8) !void {
        const text = self.pane.selectedText() orelse return error.TestUnexpectedResult;
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }

    fn typeText(self: *Fixture, text: []const u8) void {
        _ = self.copy.field.?.composer.insert(text);
        self.copy.update(&self.pane);
    }
};

test "移動は、文字のある所に収まる" {
    var f: Fixture = undefined;
    try f.init(12, 4, "ab  漢字x\r\n\r\n  foo.c bar");
    defer f.deinit();
    try f.at(2, 11);
    _ = try f.press("g");
    try f.at(0, 0);
    _ = try f.press("$");
    try f.at(0, 8);
    _ = try f.press("l");
    try f.at(0, 8);
    // 全角文字は1つと数える
    _ = try f.press("h");
    try f.at(0, 6);
    _ = try f.press("hl");
    try f.at(0, 6);
    // 空の行を通っても、桁を覚えている
    _ = try f.press("j");
    try f.at(1, 0);
    _ = try f.press("j");
    try f.at(2, 6);
    _ = try f.press("^");
    try f.at(2, 2);
    _ = try f.press("0hkkk");
    try f.at(0, 0);
    // 行末は、短い行でも長い行でも行末
    _ = try f.press("$jj");
    try f.at(2, 10);
    _ = try f.press("G");
    try f.at(2, 0);
}

test "単語ごとの移動は、行をまたぐ" {
    var f: Fixture = undefined;
    try f.init(12, 4, "ab  漢字x\r\n\r\n  foo.c bar");
    defer f.deinit();
    _ = try f.press("gw");
    try f.at(0, 4);
    _ = try f.press("w");
    try f.at(0, 8);
    _ = try f.press("w");
    try f.at(2, 2);
    _ = try f.press("ww");
    try f.at(2, 8);
    _ = try f.press("bbb");
    try f.at(0, 4);
    _ = try f.press("0e");
    try f.at(0, 1);
    _ = try f.press("e");
    try f.at(0, 6);
    _ = try f.press("e");
    try f.at(0, 8);
    _ = try f.press("e");
    try f.at(2, 6);
    _ = try f.press("gb");
    try f.at(0, 0);
}

test "文字、行、矩形で選ぶ" {
    var f: Fixture = undefined;
    try f.init(8, 4, "abcd\r\nef\r\n漢字ij");
    defer f.deinit();
    _ = try f.press("glsjj");
    try f.selected("bcd\nef\n漢");
    _ = try f.press("o");
    try f.at(0, 1);
    try f.selected("bcd\nef\n漢");
    // 種類を替えても、始めた所は変わらない
    _ = try f.press("V");
    try f.selected("abcd\nef\n漢字ij");
    _ = try f.press("ov");
    try f.selected("ab\nef\n漢");
    // 矩形は、文字のない所へも伸びる
    _ = try f.press("klll");
    try f.selected("bcd\nf");
    try testing.expectEqual(.stay, try f.press("x"));
    try testing.expectEqual(null, f.pane.selectedText());
    try testing.expectEqual(.close, try f.press("x"));
    try testing.expectEqual(.close, try f.press("y"));
    try testing.expectEqual(.copy, try f.press("sy"));
    // 同じ操作で、選択をやめる
    try testing.expectEqual(.close, try f.press("sy"));
}

test "マウスで引き、種類を替える" {
    var f: Fixture = undefined;
    try f.init(8, 4, "abcd\r\nef\r\nghijk");
    defer f.deinit();
    const p = &f.pane;
    f.copy.drag(p, .{ .line = 0, .col = 1 }, .{ .line = 1, .col = 5 });
    try f.selected("bcd\nef");
    f.copy.cycle(p);
    try testing.expectEqual(.block, f.copy.select);
    try f.at(1, 5);
    try f.selected("bcd\nf");
    f.copy.drag(p, .{ .line = 0, .col = 1 }, .{ .line = 2, .col = 2 });
    try f.selected("bc\nf\nhi");
    f.copy.cycle(p);
    try f.selected("bcd\nef\nghi");
    // 選び直しても、種類は引き継ぐ
    f.copy.setSelect(p, .none);
    f.copy.drag(p, .{ .line = 2, .col = 3 }, .{ .line = 2, .col = 1 });
    try f.selected("hij");
    // 行を選んだ後でも、引けば文字から文字まで
    f.copy.setSelect(p, .none);
    _ = try f.press("V");
    try testing.expectEqual(.line, f.copy.select);
    f.copy.setSelect(p, .none);
    f.copy.drag(p, .{ .line = 1, .col = 1 }, .{ .line = 0, .col = 2 });
    try f.selected("cd\nef");
    f.copy.selectLine(p, .{ .line = 0, .col = 1 });
    try f.selected("abcd");
    f.copy.cycle(p);
    try testing.expectEqual(.char, f.copy.select);
}

test "単語と行をクリックで選ぶ" {
    var f: Fixture = undefined;
    try f.init(20, 4, "ab /usr/x (漢字かな)\r\nef");
    defer f.deinit();
    const p = &f.pane;
    f.copy.dragWord(p, .{ .line = 0, .col = 5 }, .{ .line = 0, .col = 5 });
    try f.selected("/usr/x");
    f.copy.dragWord(p, .{ .line = 0, .col = 5 }, .{ .line = 0, .col = 13 });
    try f.selected("/usr/x (漢字");
    f.copy.dragWord(p, .{ .line = 0, .col = 13 }, .{ .line = 0, .col = 0 });
    try f.selected("ab /usr/x (漢字");
    f.copy.selectLine(p, .{ .line = 0, .col = 5 });
    try f.selected("ab /usr/x (漢字かな)");
    f.copy.drag(p, .{ .line = 0, .col = 5 }, .{ .line = 1, .col = 0 });
    try f.selected("ab /usr/x (漢字かな)\nef");
}

test "出力が届いても、見ている所は動かない" {
    var f: Fixture = undefined;
    try f.init(8, 3, "1\r\n2\r\n3\r\n4\r\n5");
    defer f.deinit();
    try testing.expectEqual(2, f.pane.visibleTop());
    _ = try f.press("0s");
    f.pane.vt.write("\r\n6\r\n7");
    try testing.expectEqual(2, f.pane.visibleTop());
    try f.at(4, 0);
    try f.selected("5");
    // 一番下まで送っても、止まったまま
    _ = try f.press("jj");
    try testing.expectEqual(4, f.pane.visibleTop());
    f.pane.vt.write("\r\n8");
    try testing.expectEqual(4, f.pane.visibleTop());
    // 画面だけを送ると、カーソルは中に収まる
    _ = try f.press("K");
    try testing.expectEqual(3, f.pane.visibleTop());
    try f.at(5, 0);
    _ = try f.press("uu");
    try testing.expectEqual(1, f.pane.visibleTop());
    try f.at(3, 0);
    _ = try f.press("H");
    try f.at(1, 0);
    // 代替画面に替わると、続けられない
    f.pane.vt.write("\x1b[?1049h");
    try testing.expectEqual(null, f.copy.cursor(&f.pane));
    try testing.expectEqual(.close, try f.press("j"));
    f.pane.vt.write("\x1b[?1049l");
}

test "プロンプトの間を動き、出力を選ぶ" {
    var f: Fixture = undefined;
    try f.init(10, 3, "\x1b]133;A\x07$ a\r\n\x1b]133;C\x071\r\n2\r\n3\r\n4\r\n\x1b]133;A\x07$ ");
    defer f.deinit();
    try f.at(5, 2);
    _ = try f.press("O");
    try f.at(1, 0);
    try testing.expectEqual(1, f.pane.visibleTop());
    try f.selected("1\n2\n3\n4");
    try testing.expectEqual(.stay, try f.press("x["));
    try f.at(0, 0);
    _ = try f.press("[");
    try testing.expectEqual(.no_prompt, f.copy.notice);
    _ = try f.press("]");
    try f.at(5, 0);
    try testing.expectEqual(.none, f.copy.notice);
    // 目印を付けないシェル
    f.pane.vt.write("\x1b[H\x1b[2J\x1b[3J");
    _ = try f.press("O");
    try testing.expectEqual(.no_output, f.copy.notice);
}

test "検索" {
    var f: Fixture = undefined;
    try f.init(10, 3, "foo\r\nbar foo\r\nx\r\ny\r\nfoo z\r\nbaz");
    defer f.deinit();
    const p = &f.pane;
    f.copy.openField(p, true, false);
    f.typeText("ba");
    try f.at(5, 0);
    f.typeText("r");
    try f.at(1, 0);
    // 見つからなければ始めた所
    f.typeText("!");
    try f.at(5, 2);
    try testing.expectEqual(.missing, f.copy.notice);
    try testing.expectEqual(.stay, f.copy.cancel(p));
    try f.at(5, 2);

    f.copy.openField(p, true, false);
    f.typeText("foo");
    f.copy.accept(p);
    try f.at(4, 0);
    _ = try f.press("n");
    try f.at(1, 4);
    _ = try f.press("nn");
    try f.at(0, 0);
    try testing.expectEqual(.oldest, f.copy.notice);
    // 逆向きと、選択を伸ばすこと
    _ = try f.press("sN");
    try f.selected("foo\nbar f");
    // 空のまま決定すると、前に探したものの続き
    f.copy.openField(p, false, false);
    f.copy.accept(p);
    try f.at(4, 0);
    f.copy.openField(p, true, true);
    try testing.expectEqual(.close, f.copy.cancel(p));
}
