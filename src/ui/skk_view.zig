//! SKK の未確定文字列、候補一覧、モードを、ペインの上に重ねて描く。グリッドには書き込まない。

const std = @import("std");
const im = @import("imshim.zig");
const Fonts = @import("grid_view.zig").Fonts;
const engine = @import("../skk/engine.zig");
const width_of = @import("../vt/width.zig").provisional;

const Rgb = [3]u8;

const inline_bg: Rgb = .{ 0x30, 0x34, 0x48 };
const word_bg: Rgb = .{ 0x3A, 0x50, 0x3A };
const panel_bg: Rgb = .{ 0x28, 0x2C, 0x3C };
const text_fg: Rgb = .{ 0xF0, 0xF0, 0xF0 };
const key_fg: Rgb = .{ 0xF0, 0xC0, 0x60 };
const note_fg: Rgb = .{ 0xA0, 0xA8, 0xB8 };

const Kind = enum { mark, text, word, key, note };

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
            const width: u16 = width_of(c);
            if (width > self.cols or self.len == self.items.len) return;
            if (width == 0) {
                // 結合文字は、前の文字に重ねる
                if (self.len == 0) continue;
                var item = self.items[self.len - 1];
                item.char = c;
                self.push(item);
                continue;
            }
            if (self.col + width > self.cols) self.newline();
            self.push(.{ .row = self.row, .col = self.col, .width = width, .char = c, .kind = kind });
            self.col += width;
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

    /// 次の width セルが行の途中で切れるなら、先に折り返す
    fn keep(self: *Flow, width: usize) void {
        if (self.col > 0 and self.col + width > self.cols) self.newline();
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
        .zenkaku => .{ 0xF0, 0xC0, 0x60 },
    };
}

pub fn noticeText(notice: engine.Notice) []const u8 {
    return switch (notice) {
        .none => "",
        .no_candidate => "候補がありません",
        .no_more_candidate => "これ以上候補がありません",
        .already_preedit => "すでに▽モードです",
        .invalid_key => "一覧にないキーです",
        .unsupported => "まだ使えない機能です",
    };
}

/// 未確定のものがあり、カーソルの代わりに描くか
pub fn active(view: *const engine.View) bool {
    return view.state != .direct or view.pending.len > 0;
}

/// 置き場所を決めたもの
const Layout = struct {
    text: Flow,
    /// 未確定文字列の終わり
    end: struct { row: i32, col: u16 },
    panel: Flow,
    /// 候補一覧の行の範囲。なければ同じ値
    panel_from: i32 = 0,
    panel_to: i32 = 0,

    /// row と col はカーソルの位置
    fn init(self: *Layout, view: *const engine.View, keys: []const u8, row: u16, col: u16, cols: u16, rows: u16) void {
        self.* = .{
            .text = .{ .row = row, .col = col, .cols = cols },
            .end = undefined,
            .panel = .{ .row = 0, .col = 0, .cols = cols },
        };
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
        // 行末ちょうどで終わったら、カーソルは次の行へ
        if (text.col >= cols) text.newline();
        // 画面の下にはみ出したら、終わりが見えるように上へずらす
        const over = @max(0, text.row - (@as(i32, rows) - 1));
        for (text.slice()) |*item| item.row -= over;
        self.end = .{ .row = text.row - over, .col = text.col };
        const start = @as(i32, row) - over;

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
        self.panel_from = if (self.end.row + height < rows) self.end.row + 1 else @max(0, start - height);
        self.panel_to = self.panel_from + height;
        for (self.panel.slice()) |*item| item.row += self.panel_from;
    }

    fn occupies(self: *Layout, row: i32, from: usize) bool {
        if (row >= self.panel_from and row < self.panel_to) return true;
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
};

pub fn draw(fonts: *Fonts, view: *const engine.View, keys: []const u8, place: Place) void {
    const cw = fonts.cell_width;
    const ch = fonts.cell_height;
    var layout: Layout = undefined;
    const at = place.cursor;
    if (at) |c| {
        layout.init(view, keys, c.row, c.col, place.cols, place.rows);
        if (active(view)) {
            drawItems(fonts, &layout.text, place, true);
            const x = place.x + @as(f32, @floatFromInt(layout.end.col)) * cw;
            const y = place.y + @as(f32, @floatFromInt(layout.end.row)) * ch;
            im.im_rect(x, y, x + 2, y + ch, pack(cursorColor(view) orelse text_fg));
        }
        if (layout.panel_to > layout.panel_from) {
            const y0 = place.y + @as(f32, @floatFromInt(layout.panel_from)) * ch;
            const y1 = place.y + @as(f32, @floatFromInt(@min(layout.panel_to, place.rows))) * ch;
            im.im_rect(place.x, y0, place.x + @as(f32, @floatFromInt(place.cols)) * cw, y1, pack(panel_bg));
            drawItems(fonts, &layout.panel, place, false);
        }
    }

    if (!place.status) return;
    // モードと知らせは右下。打っている所に重なるなら、1行ずつ上へ逃げる
    var status: Flow = .{ .row = 0, .col = 0, .cols = std.math.maxInt(u16) };
    status.put(noticeText(view.notice), .text);
    if (status.len > 0) status.put(" ", .note);
    status.put(label(view), .key);
    if (status.len == 0 or status.col > place.cols) return;
    const from = place.cols - status.col;
    var row: i32 = @as(i32, place.rows) - 1;
    if (at) |c| while (row > 0 and (layout.occupies(row, from) or (c.row == row and c.col >= from))) : (row -= 1) {};
    for (status.slice()) |*item| {
        item.row = row;
        item.col += from;
    }
    const x = place.x + @as(f32, @floatFromInt(from)) * cw;
    const y = place.y + @as(f32, @floatFromInt(row)) * ch;
    im.im_rect(x, y, x + @as(f32, @floatFromInt(status.col)) * cw, y + ch, pack(panel_bg));
    drawItems(fonts, &status, place, false);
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
                im.im_rect(x, y, x + cells * cw, y + ch, pack(if (item.kind == .word) word_bg else inline_bg));
            } else if (item.char != ' ') fonts.draw(item.char, x, y, cells, pack(switch (item.kind) {
                .mark, .key => key_fg,
                .text, .word => text_fg,
                .note => note_fg,
            }), false);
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
    };
}
