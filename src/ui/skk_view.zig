//! SKK の未確定文字列、候補一覧、モードと、1行入力の欄を、ペインの上に重ねて描く。グリッドには書き込まない。

const std = @import("std");
const im = @import("imshim.zig");
const Fonts = @import("grid_view.zig").Fonts;
const engine = @import("../skk/engine.zig");
const width = @import("../vt/width.zig");

/// 描いているペインに合わせる。`draw` が決める
var width_of: width.Fn = width.narrow;

const Rgb = [3]u8;

const inline_bg: Rgb = .{ 0x30, 0x34, 0x48 };
const word_bg: Rgb = .{ 0x3A, 0x50, 0x3A };
const panel_bg: Rgb = .{ 0x28, 0x2C, 0x3C };
const text_fg: Rgb = .{ 0xF0, 0xF0, 0xF0 };
const key_fg: Rgb = .{ 0xF0, 0xC0, 0x60 };
const note_fg: Rgb = .{ 0xA0, 0xA8, 0xB8 };

const Kind = enum { mark, text, word, key, note, prompt, plain };

const Item = struct {
    row: i32,
    col: u16,
    width: u16,
    char: u21,
    kind: Kind,
};

/// 文字を左から並べ、右端で折り返す
const Flow = struct {
    items: [2048]Item = undefined,
    len: usize = 0,
    row: i32,
    col: u16,
    cols: u16,

    fn put(self: *Flow, text: []const u8, kind: Kind) void {
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepoint()) |c| {
            const cells: u16 = width_of(c);
            if (cells > self.cols or self.len == self.items.len) return;
            if (cells == 0) {
                // 結合文字は、前の文字に重ねる
                if (self.len == 0) continue;
                var item = self.items[self.len - 1];
                item.char = c;
                self.push(item);
                continue;
            }
            if (self.col + cells > self.cols) self.newline();
            self.push(.{ .row = self.row, .col = self.col, .width = cells, .char = c, .kind = kind });
            self.col += cells;
        }
    }

    fn push(self: *Flow, item: Item) void {
        self.items[self.len] = item;
        self.len += 1;
    }

    fn newline(self: *Flow) void {
        self.row += 1;
        self.col = 0;
    }

    /// 次の cells セルが行の途中で切れるなら、先に折り返す
    fn keep(self: *Flow, cells: usize) void {
        if (self.col > 0 and self.col + cells > self.cols) self.newline();
    }

    fn slice(self: *Flow) []Item {
        return self.items[0..self.len];
    }
};

fn textWidth(text: []const u8) usize {
    var it = (std.unicode.Utf8View.init(text) catch return 0).iterator();
    var n: usize = 0;
    while (it.nextCodepoint()) |c| n += width_of(c);
    return n;
}

/// 画面の下端に出すモードの名前。ascii では出さない
pub fn label(view: *const engine.View) []const u8 {
    if (view.abbrev) return "[abbrev]";
    return switch (view.mode) {
        .ascii => "",
        .hiragana => "[かな]",
        .katakana => "[カナ]",
        .halfwidth => "[ｶﾅ]",
        .zenkaku => "[全英]",
    };
}

/// モードを示すカーソルの色。null なら普段の色
pub fn cursorColor(view: *const engine.View) ?Rgb {
    if (view.abbrev) return .{ 0x70, 0xB0, 0xF0 };
    return switch (view.mode) {
        .ascii => null,
        .hiragana => .{ 0xF0, 0x90, 0xA0 },
        .katakana => .{ 0x80, 0xD0, 0x80 },
        .halfwidth => .{ 0xB8, 0x98, 0xF0 },
        .zenkaku => .{ 0xF0, 0xC0, 0x60 },
    };
}

pub fn noticeText(notice: engine.Notice) []const u8 {
    return switch (notice) {
        .none => "",
        .too_deep => "これ以上、辞書登録を重ねられません",
        .already_preedit => "すでに▽モードです",
        .invalid_key => "一覧にないキーです",
        .no_completion => "ほかに補完できる見出しはありません",
        .invalid_code => "文字コードが正しくありません",
        .number_kinds => "#0 12 #1 １２ #2 一二 #3 十二 #4 再変換 #5 拾弐 #8 1,200 #9 １二",
    };
}

/// 未確定のものがあり、カーソルの代わりに描くか
pub fn active(view: *const engine.View) bool {
    return view.state != .direct or view.pending.len > 0;
}

/// 1行入力の欄
pub const Line = struct {
    prompt: []const u8,
    before: []const u8,
    after: []const u8,
};

/// 置き場所を決めたもの
const Layout = struct {
    text: Flow,
    /// 未確定文字列の始まりの行
    start: i32 = 0,
    /// 未確定文字列の終わり
    end: struct { row: i32, col: u16 },
    panel: Flow,
    /// 候補一覧の行の範囲。なければ同じ値
    panel_from: i32 = 0,
    panel_to: i32 = 0,
    /// 欄の行の範囲。なければ同じ値
    line_from: i32 = 0,
    line_to: i32 = 0,

    /// row と col はカーソルの位置
    fn init(self: *Layout, view: *const engine.View, keys: []const u8, row: u16, col: u16, cols: u16, rows: u16) void {
        self.* = .{
            .text = .{ .row = row, .col = col, .cols = cols },
            .end = undefined,
            .panel = .{ .row = 0, .col = 0, .cols = cols },
        };
        self.compose(view);
        const text = &self.text;
        // 行末ちょうどで終わったら、カーソルは次の行へ
        if (text.col >= cols) text.newline();
        // 画面の下にはみ出したら、終わりが見えるように上へずらす
        const over = @max(0, text.row - (@as(i32, rows) - 1));
        for (text.slice()) |*item| item.row -= over;
        self.end = .{ .row = text.row - over, .col = text.col };
        self.start = @as(i32, row) - over;
        self.placePanel(view, keys, self.start, self.end.row + 1, rows);
    }

    /// 欄は左端から始める。below の行から下に置き、入らなければ above の行より上に置く
    fn initLine(self: *Layout, line: *const Line, view: *const engine.View, keys: []const u8, above: i32, below: i32, cols: u16, rows: u16) void {
        self.* = .{
            .text = .{ .row = 0, .col = 0, .cols = cols },
            .end = undefined,
            .panel = .{ .row = 0, .col = 0, .cols = cols },
        };
        const text = &self.text;
        text.put(line.prompt, .prompt);
        text.put(line.before, .plain);
        self.compose(view);
        if (text.col >= cols) text.newline();
        self.end = .{ .row = text.row, .col = text.col };
        text.put(line.after, .plain);

        const height = text.row + 1;
        var from = if (below + height <= rows) below else @max(0, above - height);
        // 長すぎるときは、カーソルのある行を見せる
        if (from + height > rows) from = @max(rows - height, -self.end.row);
        for (text.slice()) |*item| item.row += from;
        self.end.row += from;
        self.line_from = @max(0, from);
        self.line_to = @min(rows, from + height);
        self.placePanel(view, keys, self.line_from, self.line_to, rows);
    }

    /// 未確定文字列を並べる
    fn compose(self: *Layout, view: *const engine.View) void {
        const text = &self.text;
        switch (view.state) {
            .direct => {},
            .preedit => {
                text.put("▽", .mark);
                text.put(view.midashi, .text);
                if (view.okuri_started) text.put("*", .note);
                text.put(view.okuri, .text);
            },
            .select => {
                text.put("▼", .mark);
                if (view.candidate) |c| {
                    text.put(c.word, .word);
                    text.put(view.okuri, .word);
                    text.put(view.suffix, .text);
                    if (view.show_annotation and c.annotation.len > 0) {
                        text.put(" ", .note);
                        text.put(c.annotation, .note);
                    }
                }
            },
            .list => {
                text.put("▼", .mark);
                text.put(view.midashi, .text);
                if (view.okuri.len > 0) text.put("*", .note);
                text.put(view.okuri, .text);
                text.put(view.suffix, .text);
            },
        }
        text.put(view.pending, .text);
    }

    /// 候補一覧を、below の行から下か、above の行より上に置く
    fn placePanel(self: *Layout, view: *const engine.View, keys: []const u8, above: i32, below: i32, rows: u16) void {
        if (view.state != .list) return;
        for (view.page, 0..) |c, i| {
            const note = if (view.show_annotation) c.annotation else "";
            const note_width = if (note.len > 0) textWidth(note) + 1 else 0;
            self.panel.keep(2 + textWidth(c.word) + note_width);
            self.panel.put(keys[i..][0..1], .key);
            self.panel.put(":", .note);
            self.panel.put(c.word, .text);
            if (note.len > 0) {
                self.panel.put(";", .note);
                self.panel.put(note, .note);
            }
            self.panel.put("  ", .note);
        }
        var buf: [32]u8 = undefined;
        const rest = std.fmt.bufPrint(&buf, "[残り {d}]", .{view.remaining}) catch "";
        self.panel.keep(textWidth(rest));
        self.panel.put(rest, .note);
        // 下に入らなければ、上に出す
        const height = self.panel.row + 1;
        self.panel_from = if (below + height <= rows) below else @max(0, above - height);
        self.panel_to = self.panel_from + height;
        for (self.panel.slice()) |*item| item.row += self.panel_from;
    }

    fn occupies(self: *Layout, row: i32, from: usize) bool {
        if (row >= self.panel_from and row < self.panel_to) return true;
        if (row >= self.line_from and row < self.line_to) return true;
        if (self.end.row == row and self.end.col >= from) return true;
        for (self.text.slice()) |item| if (item.row == row and item.col + item.width > from) return true;
        return false;
    }
};

pub const Place = struct {
    x: f32,
    y: f32,
    cols: u16,
    rows: u16,
    /// カーソルの位置。見えていなければ null
    cursor: ?struct { row: u16, col: u16 },
    /// モードと知らせを出すか
    status: bool = true,
    /// 欄を置く行。null なら、打っている所の近くか一番上
    line_row: ?u16 = null,
    width: width.Fn,
};

pub const Shown = struct {
    /// シェルのカーソルの位置に出すもの。なければ null
    base: ?*const engine.View,
    line: ?Line,
    /// キーを受けている SKK。欄があれば欄の中に、なければ base と同じ。切られていれば null
    top: ?*const engine.View,
};

pub fn draw(fonts: *Fonts, shown: Shown, keys: []const u8, place: Place) void {
    width_of = place.width;
    var base: ?Layout = null;
    var line: ?Layout = null;
    if (place.cursor) |c| if (shown.base) |v| {
        base = @as(Layout, undefined);
        // 登録の間は、元の候補一覧は選べないので出さない
        var view = v.*;
        if (shown.line != null) view.page = &.{};
        base.?.init(&view, keys, c.row, c.col, place.cols, place.rows);
        if (shown.line != null) base.?.panel_to = base.?.panel_from;
        if (active(&view)) drawComposition(fonts, &base.?, &view, place);
        drawPanel(fonts, &base.?, place);
    };
    if (shown.line) |*l| {
        const nothing: engine.View = .{ .mode = .ascii, .state = .direct, .abbrev = false, .notice = .none, .pending = "" };
        const view = shown.top orelse &nothing;
        line = @as(Layout, undefined);
        // 登録は打っている所の近くに、タブ名は一番上に出す
        const above: i32, const below: i32 = if (place.line_row) |row|
            .{ row + 1, row }
        else if (base) |*b|
            .{ b.start, b.end.row + 1 }
        else if (place.cursor == null and shown.base != null) .{ place.rows, place.rows } else .{ 0, 0 };
        line.?.initLine(l, view, keys, above, below, place.cols, place.rows);
        fillRows(fonts, place, line.?.line_from, line.?.line_to);
        drawComposition(fonts, &line.?, view, place);
        drawPanel(fonts, &line.?, place);
    }

    if (!place.status) return;
    const cw = fonts.cell_width;
    const ch = fonts.cell_height;
    const view = shown.top orelse return;
    // モードと知らせは右下。打っている所に重なるなら、1行ずつ上へ逃げる
    var status: Flow = .{ .row = 0, .col = 0, .cols = std.math.maxInt(u16) };
    status.put(noticeText(view.notice), .text);
    if (status.len > 0) status.put(" ", .note);
    status.put(label(view), .key);
    if (status.len == 0 or status.col > place.cols) return;
    const from = place.cols - status.col;
    var row: i32 = @as(i32, place.rows) - 1;
    while (row > 0) : (row -= 1) {
        if (place.cursor) |c| if (c.row == row and c.col >= from) continue;
        if (base) |*l| if (l.occupies(row, from)) continue;
        if (line) |*l| if (l.occupies(row, from)) continue;
        break;
    }
    for (status.slice()) |*item| {
        item.row = row;
        item.col += from;
    }
    const x = place.x + @as(f32, @floatFromInt(from)) * cw;
    const y = place.y + @as(f32, @floatFromInt(row)) * ch;
    im.im_rect(x, y, x + @as(f32, @floatFromInt(status.col)) * cw, y + ch, pack(panel_bg));
    drawItems(fonts, &status, place, false);
}

/// 未確定文字列と、打つ位置
fn drawComposition(fonts: *Fonts, layout: *Layout, view: *const engine.View, place: Place) void {
    drawItems(fonts, &layout.text, place, true);
    const x = place.x + @as(f32, @floatFromInt(layout.end.col)) * fonts.cell_width;
    const y = place.y + @as(f32, @floatFromInt(layout.end.row)) * fonts.cell_height;
    im.im_rect(x, y, x + 2, y + fonts.cell_height, pack(cursorColor(view) orelse text_fg));
}

fn drawPanel(fonts: *Fonts, layout: *Layout, place: Place) void {
    if (layout.panel_to <= layout.panel_from) return;
    fillRows(fonts, place, layout.panel_from, layout.panel_to);
    drawItems(fonts, &layout.panel, place, false);
}

fn fillRows(fonts: *Fonts, place: Place, from: i32, to: i32) void {
    const y0 = place.y + @as(f32, @floatFromInt(from)) * fonts.cell_height;
    const y1 = place.y + @as(f32, @floatFromInt(@min(to, place.rows))) * fonts.cell_height;
    im.im_rect(place.x, y0, place.x + @as(f32, @floatFromInt(place.cols)) * fonts.cell_width, y1, pack(panel_bg));
}

fn drawItems(fonts: *Fonts, flow: *Flow, place: Place, background: bool) void {
    const cw = fonts.cell_width;
    const ch = fonts.cell_height;
    for ([_]bool{ true, false }) |back| {
        if (back and !background) continue;
        for (flow.slice()) |item| {
            if (item.row < 0 or item.row >= place.rows) continue;
            const x = place.x + @as(f32, @floatFromInt(item.col)) * cw;
            const y = place.y + @as(f32, @floatFromInt(item.row)) * ch;
            const cells: f32 = @floatFromInt(item.width);
            if (back) {
                if (item.kind == .prompt or item.kind == .plain) continue;
                im.im_rect(x, y, x + cells * cw, y + ch, pack(if (item.kind == .word) word_bg else inline_bg));
            } else if (item.char != ' ') fonts.draw(item.char, x, y, cells, pack(switch (item.kind) {
                .mark, .key, .prompt => key_fg,
                .text, .word, .plain => text_fg,
                .note => note_fg,
            }), .{});
        }
    }
}

fn pack(c: Rgb) u32 {
    return 0xFF000000 | @as(u32, c[2]) << 16 | @as(u32, c[1]) << 8 | c[0];
}

const testing = std.testing;
const dict = @import("../skk/dict.zig");

fn viewOf(state: engine.State) engine.View {
    return .{ .mode = .hiragana, .state = state, .abbrev = false, .notice = .none, .pending = "" };
}

test "未確定文字列は、行末で折り返し、下にはみ出せば上へずれる" {
    var view = viewOf(.preedit);
    view.midashi = "かんじ";
    var l: Layout = undefined;
    l.init(&view, "", 1, 7, 10, 4);
    // ▽か が1行目、んじ が2行目
    try testing.expectEqual(1, l.text.items[1].row);
    try testing.expectEqual(8, l.text.items[1].col);
    try testing.expectEqual(2, l.text.items[2].row);
    try testing.expectEqual(0, l.text.items[2].col);
    try testing.expectEqual(2, l.end.row);
    try testing.expectEqual(4, l.end.col);

    l.init(&view, "", 3, 7, 10, 4);
    try testing.expectEqual(2, l.text.items[0].row);
    try testing.expectEqual(3, l.end.row);

    // ちょうど行末で終わる
    l.init(&view, "", 0, 3, 10, 4);
    try testing.expectEqual(1, l.end.row);
    try testing.expectEqual(0, l.end.col);
}

test "候補一覧は、下になければ上に出し、候補の途中で折り返さない" {
    const page = [_]dict.Candidate{ .{ .word = "漢字", .annotation = "" }, .{ .word = "感じ", .annotation = "" }, .{ .word = "幹事", .annotation = "" } };
    var view = viewOf(.list);
    view.midashi = "かんじ";
    view.page = &page;
    view.remaining = 4;
    var l: Layout = undefined;
    l.init(&view, "asdfjkl", 0, 0, 20, 10);
    try testing.expectEqual(1, l.panel_from);
    try testing.expectEqual(3, l.panel_to);
    var keys: usize = 0;
    for (l.panel.slice()) |item| if (item.kind == .key) {
        // 1行に2つずつ
        try testing.expectEqual(@as(i32, if (keys < 2) 1 else 2), item.row);
        keys += 1;
    };
    try testing.expectEqual(3, keys);

    l.init(&view, "asdfjkl", 9, 0, 20, 10);
    try testing.expectEqual(7, l.panel_from);
    try testing.expectEqual(9, l.panel_to);
    try testing.expect(l.occupies(9, 5));
    try testing.expect(!l.occupies(9, 15));
}

test "欄は打っている所の下に出し、入らなければ上に出す" {
    const line: Line = .{ .prompt = "登録: ", .before = "ab", .after = "cd" };
    var view = viewOf(.preedit);
    view.midashi = "か";
    var l: Layout = undefined;
    // 登録: ab▽かcd は 13 セル
    l.initLine(&line, &view, "", 3, 4, 20, 10);
    try testing.expectEqual(4, l.line_from);
    try testing.expectEqual(5, l.line_to);
    try testing.expectEqual(4, l.end.row);
    try testing.expectEqual(11, l.end.col);
    l.initLine(&line, &view, "", 9, 10, 20, 10);
    try testing.expectEqual(8, l.line_from);
    // 2行になれば、2行ぶん上へ
    l.initLine(&line, &view, "", 9, 10, 10, 10);
    try testing.expectEqual(7, l.line_from);
    try testing.expectEqual(9, l.line_to);
    // 候補一覧は、欄を避ける
    const page = [_]dict.Candidate{.{ .word = "漢字", .annotation = "" }};
    view.state = .list;
    view.page = &page;
    l.initLine(&line, &view, "a", 9, 10, 20, 10);
    try testing.expectEqual(9, l.panel_from);
    l.initLine(&line, &view, "a", 10, 10, 20, 10);
    try testing.expectEqual(9, l.line_from);
    try testing.expectEqual(8, l.panel_from);
    try testing.expectEqual(9, l.panel_to);
}

test "狭い画面や長い文字列でも、列は画面内に収まる" {
    var view = viewOf(.list);
    view.midashi = "ながいながいみだしご";
    const page = [_]dict.Candidate{.{ .word = "とてもとても長い候補", .annotation = "注釈" }};
    view.page = &page;
    view.show_annotation = true;
    var l: Layout = undefined;
    for (1..30) |cols| for (1..6) |rows| for (0..cols) |col| for (0..rows) |row| {
        l.init(&view, "a", @intCast(row), @intCast(col), @intCast(cols), @intCast(rows));
        for (l.text.slice()) |item| try testing.expect(item.col + item.width <= cols);
        for (l.panel.slice()) |item| try testing.expect(item.col + item.width <= cols);
        try testing.expect(l.end.row < rows and l.end.col < cols and l.panel_from >= 0);

        const line: Line = .{ .prompt = "[辞書登録] ながい: ", .before = "とても長い文字列", .after = "とても長い文字列" };
        l.initLine(&line, &view, "a", @intCast(row), @intCast(row + 1), @intCast(cols), @intCast(rows));
        for (l.text.slice()) |item| try testing.expect(item.col + item.width <= cols);
        try testing.expect(l.end.row >= 0 and l.end.row < rows and l.end.col < cols);
        try testing.expect(l.line_from >= 0 and l.line_from < l.line_to and l.line_to <= rows and l.panel_from >= 0);
    };
}
