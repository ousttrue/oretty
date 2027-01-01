//! Grid を描く。

const std = @import("std");
const Allocator = std.mem.Allocator;
const im = @import("imshim.zig");
const core = @import("../vt/core.zig");
const Grid = @import("../vt/grid.zig").Grid;
const width_of = @import("../vt/width.zig").narrow;
const selection = @import("../app/selection.zig");
const box_drawing = @import("box_drawing.zig");
const color_glyphs = @import("../font/color_glyphs.zig");

comptime {
    @export(&color_glyphs.colorLayers, .{ .name = "oretty_color_layers" });
    const bitmap_glyphs = @import("../font/bitmap_glyphs.zig");
    @export(&bitmap_glyphs.bitmapGlyph, .{ .name = "oretty_bitmap_glyph" });
    @export(&bitmap_glyphs.bitmapAdvance, .{ .name = "oretty_bitmap_advance" });
    @export(&bitmap_glyphs.bitmapMetrics, .{ .name = "oretty_bitmap_metrics" });
    @export(&bitmap_glyphs.bitmapLoad, .{ .name = "oretty_bitmap_load" });
    @export(&bitmap_glyphs.bitmapFree, .{ .name = "oretty_bitmap_free" });
}
const image_view = @import("image_view.zig");
const ImageView = image_view.ImageView;

const schemes = @import("../app/schemes.zig");
const Palette = @import("../vt/palette.zig").Palette;

/// 描くときに使う色。文字などはペインごとに変わり、検索は設定で決まる
pub const Colors = struct {
    palette: *const Palette,
    foreground: Rgb,
    background: Rgb,
    search: Rgb,

    pub fn init(palette: *const Palette, scheme: *const schemes.Scheme) Colors {
        return .{
            .palette = palette,
            .foreground = palette.get(Palette.foreground),
            .background = palette.get(Palette.background),
            .search = scheme.search,
        };
    }
};

pub const Rgb = schemes.Rgb;

/// コピーモードの枠、札、カーソルの色
pub const accent: Rgb = .{ 0xFF, 0x9F, 0x30 };
/// 選んだ所の地の色。オレンジのカーソルが埋もれないように、反対の色にする
const chosen_back: Rgb = .{ 0x4F, 0xC3, 0xF7 };
/// accent と chosen_back の上の文字
pub const accent_ink: Rgb = .{ 0x18, 0x14, 0x10 };

fn resolve(colors: *const Colors, color: core.Color, default: Rgb) Rgb {
    return switch (color) {
        .default => default,
        .indexed => |n| colors.palette.get(n),
        .rgb => |rgb| rgb,
    };
}

pub fn pack(c: Rgb) u32 {
    return 0xFF000000 | @as(u32, c[2]) << 16 | @as(u32, c[1]) << 8 | c[0];
}

fn mix(a: Rgb, b: Rgb) Rgb {
    var out: Rgb = undefined;
    for (&out, a, b) |*o, x, y| o.* = @intCast((@as(u16, x) + y) / 2);
    return out;
}

/// 使うフォントの並びと、そこから決まるセルの寸法
pub const Fonts = struct {
    gpa: Allocator,
    list: std.ArrayList(Font) = .empty,
    /// 読んだファイル。文字列は足した側が持つ
    sources: std.ArrayList([]const u8) = .empty,
    /// タブ名に使う。すべてのフォントを1つにまとめたもの
    ui: c_int = -1,
    /// 内蔵のアイコン用フォント。私用領域では、ほかのフォントより優先する
    symbols: ?u8 = null,
    /// 絵文字の色付きの字形だけを持つもの
    color: ?Font = null,
    color_emoji: bool = true,
    /// 右隣が空白のときに、アイコンを広げる倍率
    icon_scale: f32 = 1,
    /// どのフォントに字形があるか。none はどれにもない
    chosen: std.AutoHashMapUnmanaged(u21, u8) = .empty,
    /// 色付きの字形があるか
    colored: std.AutoHashMapUnmanaged(u21, bool) = .empty,
    cell_width: f32 = 8,
    /// 1つ目のフォントの、描く大きさでの字幅。cell_width を1画素近く超えることがある
    advance: f32 = 8,
    cell_height: f32 = 16,
    ascent: f32 = 12,
    /// 行の高さの倍率。`setLineHeight` で変える
    line_height: f32 = 1,
    /// 倍率を掛ける前の高さと、文字の下の線の位置
    text_height: f32 = 16,
    text_ascent: f32 = 12,
    em: f32 = 12,
    /// 設定画面とパレットの寸法。`setPanelSize` で変える
    panel: Panel = .{},

    const none = 255;
    const Panel = struct { em: f32 = 12, cell_width: f32 = 8, text_height: f32 = 16 };
    const Font = struct { id: c_int, height_per_em: f32, size: f32 = 16 };

    pub fn deinit(self: *Fonts) void {
        self.list.deinit(self.gpa);
        self.sources.deinit(self.gpa);
        self.chosen.deinit(self.gpa);
        self.colored.deinit(self.gpa);
    }

    /// ImGui からも外す。渡したデータは、この後で解放してよい
    pub fn removeAll(self: *Fonts) void {
        for (self.list.items) |font| im.im_font_remove(font.id);
        if (self.ui >= 0) im.im_font_remove(self.ui);
        if (self.color) |font| im.im_font_remove(font.id);
        self.deinit();
    }

    /// 先に足したものを優先する。最初のものがセルの寸法を決める
    pub fn add(self: *Fonts, data: []const u8, index: u32, height_per_em: f32) !void {
        if (self.list.items.len >= none) return error.TooManyFonts;
        try self.list.ensureUnusedCapacity(self.gpa, 1);
        const size = std.math.cast(c_int, data.len) orelse return error.FontTooLarge;
        const id = im.im_font_add(data.ptr, size, index, -1);
        if (id < 0) return error.BadFont;
        const ui = im.im_font_add(data.ptr, size, index, self.ui);
        if (ui >= 0) self.ui = ui;
        self.list.appendAssumeCapacity(.{ .id = id, .height_per_em = height_per_em });
        if (self.color == null and color_glyphs.Colors.open(data, index) != null) {
            _ = self.addColor(data, index, height_per_em);
        }
    }

    /// 色付きの字形だけを使う。先に足したものを優先する
    pub fn addColor(self: *Fonts, data: []const u8, index: u32, height_per_em: f32) bool {
        if (self.color != null) return true;
        const size = std.math.cast(c_int, data.len) orelse return false;
        const id = im.im_font_add_color(data.ptr, size, index);
        if (id < 0) return false;
        self.color = .{ .id = id, .height_per_em = height_per_em };
        return true;
    }

    /// em は画素数
    pub fn setSize(self: *Fonts, em: f32) void {
        // ImGui の大きさは行の高さなので、em から直す。そろえないと、フォントごとに字の大きさが変わる
        for (self.list.items) |*font| font.size = @round(em * font.height_per_em);
        if (self.color) |*font| font.size = @round(em * font.height_per_em);
        const first = self.list.items[0];
        self.text_ascent = @round(im.im_font_ascent(first.id, first.size));
        self.text_height = @max(1, self.text_ascent + @ceil(-im.im_font_descent(first.id, first.size)));
        self.setLineHeight(self.line_height);
        self.advance = im.im_font_advance(first.id, first.size, 'M');
        // ImGui は行の高さを整数にするので、字は em より少し大きいか小さい。幅は em どおりの大きさから決める
        self.cell_width = @max(1, @round(self.advance * em * first.height_per_em / first.size));
        self.em = em;
    }

    /// ImGui の部品の大きさ。端末の文字の大きさは変えない。描いている途中では呼ばない
    pub fn setPanelSize(self: *Fonts, em: f32) void {
        const before = self.em;
        self.setSize(em);
        defer self.setSize(before);
        self.panel = .{ .em = em, .cell_width = self.cell_width, .text_height = self.text_height };
        const first = self.list.items[0];
        im.im_font_ui(if (self.ui >= 0) self.ui else first.id, first.size);
    }

    /// 文字は行の中央に置く
    pub fn setLineHeight(self: *Fonts, scale: f32) void {
        self.line_height = scale;
        self.cell_height = @max(1, @round(self.text_height * scale));
        self.ascent = self.text_ascent + @floor((self.cell_height - self.text_height) / 2);
    }

    fn choose(self: *Fonts, c: u21) u8 {
        if (self.chosen.get(c)) |i| return i;
        const private = (c >= 0xE000 and c <= 0xF8FF) or c >= 0xF0000;
        const found: u8 = found: {
            if (private) if (self.symbols) |i| if (im.im_font_has(self.list.items[i].id, c)) break :found i;
            for (self.list.items, 0..) |font, i| if (im.im_font_has(font.id, c)) break :found @intCast(i);
            break :found none;
        };
        self.chosen.put(self.gpa, c, found) catch {};
        return found;
    }

    fn hasColor(self: *Fonts, c: u21) bool {
        const font = self.color orelse return false;
        if (self.colored.get(c)) |found| return found;
        const found = im.im_font_has(font.id, c);
        self.colored.put(self.gpa, c, found) catch {};
        return found;
    }

    fn has(self: *Fonts, c: u21) bool {
        return self.choose(c) != none;
    }

    /// 字形があるか。なければ四角で出る
    pub fn canDraw(self: *Fonts, c: u21) bool {
        return box_drawing.covers(c) or self.has(c) or self.hasColor(c);
    }

    /// 斜体の傾き。約 11 度
    const italic_slant = 0.2;

    pub const Style = struct { bold: bool = false, italic: bool = false, faint: bool = false, look: EmojiLook = .auto, widen: bool = false };

    /// (x, y) はセルの左上。セル cells 個分に収める。widen なら、収まらない字形を右隣のセルまで広げる
    pub fn draw(self: *Fonts, c: u21, x: f32, y: f32, cells: f32, color: u32, style: Style) void {
        var available = self.cell_width * cells;
        if (box_drawing.covers(c)) {
            return box_drawing.draw(c, x, y, available, self.cell_height, Ink{ .color = color });
        }
        const tint = if (style.faint) color & 0x00FFFFFF | 0x80 << 24 else color;
        if (self.color_emoji and inColor(c, style.look) and self.hasColor(c)) return self.place(c, x, y, available, tint, style.widen);
        const i = self.choose(c);
        if (i == none) {
            // 白黒の字形がなければ、色付きでも四角よりはよい
            if (c >= 0x80 and self.hasColor(c)) return self.place(c, x, y, available, tint, style.widen);
            // 字形がないことを示す四角
            const x0 = x + 1;
            const y0 = y + @round(self.cell_height * 0.2);
            const x1 = x + available - 1;
            const y1 = y + @round(self.cell_height * 0.8);
            im.im_rect(x0, y0, x1, y0 + 1, color);
            im.im_rect(x0, y1 - 1, x1, y1, color);
            im.im_rect(x0, y0, x0 + 1, y1, color);
            im.im_rect(x1 - 1, y0, x1, y1, color);
            return;
        }
        if (style.widen and self.symbols == i and self.drawLargeIcon(c, x, y, color)) return;
        const font = self.list.items[i];
        var size = font.size;
        var advance = im.im_font_advance(font.id, size, c);
        if (style.widen and advance > available + 0.5) available += self.cell_width;
        // 1つ目のフォントの普通の字は、わずかに超えても縮めない
        if (advance > @max(available, if (i == 0) self.advance * cells else 0) + 0.5) {
            size = @max(1, @floor(size * available / advance));
            advance = im.im_font_advance(font.id, size, c);
        }
        // 1つ目以外は字幅がセルと合わないので、中央に置く
        const left = if (i == 0) x else x + @max(0, (available - advance) / 2);
        const ascent = im.im_font_ascent(font.id, size);
        // 文字は下の線をそろえ、アイコンは上下の中央に置く
        const top = if (self.symbols == i)
            y + @round((self.cell_height - (ascent - im.im_font_descent(font.id, size))) / 2)
        else
            y + self.ascent - @round(ascent);
        // 太字は、少しずらして2度描く
        for (0..if (style.bold) 2 else 1) |i_bold| {
            const shifted = left + @as(f32, @floatFromInt(i_bold));
            if (style.italic and self.symbols != i) {
                // 文字の中ほどを軸にして、左右へ同じくらいはみ出させる
                im.im_glyph_slanted(font.id, size, shifted, top, color, c, italic_slant, y + self.ascent - @round(self.text_ascent * 0.35));
            } else im.im_glyph(font.id, size, shifted, top, color, c);
        }
    }

    /// 内蔵のアイコンを、1セルに収めた大きさの icon_scale 倍で描く。左端はそのままで、右隣のセルへ広げる。
    /// 縦に長くて広げられなければ false
    fn drawLargeIcon(self: *Fonts, c: u21, x: f32, y: f32, color: u32) bool {
        const font = self.list.items[self.symbols.?];
        const advance = im.im_font_advance(font.id, font.size, c);
        if (advance <= 0) return false;
        const fitted = font.size * @min(1, self.cell_width / advance);
        var box = Box.of(font.id, font.size, c);
        if (box.height() <= 0) return false;
        const size = @floor(@min(fitted * self.icon_scale, font.size * self.text_height / box.height()));
        if (size <= fitted) return false;
        box = .of(font.id, size, c);
        const top = y + @round((self.cell_height - box.height()) / 2 - box.y0);
        im.im_glyph(font.id, size, x, top, color, c);
        return true;
    }

    const Box = struct {
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,

        fn of(font: c_int, size: f32, c: u21) Box {
            var box: Box = undefined;
            im.im_glyph_box(font, size, c, &box.x0, &box.y0, &box.x1, &box.y1);
            return box;
        }

        fn height(self: Box) f32 {
            return self.y1 - self.y0;
        }
    };

    /// セルの中央に、はみ出さない大きさで置く
    fn place(self: *Fonts, c: u21, x: f32, y: f32, cell: f32, color: u32, widen: bool) void {
        const font = self.color.?;
        var size = font.size;
        const advance = im.im_font_advance(font.id, size, c);
        const available = if (widen and advance > cell + 0.5) cell + self.cell_width else cell;
        if (advance > available) size = @max(1, @floor(size * available / advance));
        const left = x + @round(@max(0, (available - im.im_font_advance(font.id, size, c)) / 2));
        const height = im.im_font_ascent(font.id, size) - im.im_font_descent(font.id, size);
        im.im_glyph(font.id, size, left, y + @round((self.cell_height - height) / 2), color, c);
    }

    /// タブ名の前に出す印。U+FE0F が付いていれば、半角の記号も全角の大きさの絵文字にする
    pub fn drawMark(self: *Fonts, text: []const u8, x: f32, y: f32, color: u32) void {
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        var left = x;
        while (it.nextCodepoint()) |c| {
            var next = it;
            const look: EmojiLook = .of(&.{next.nextCodepoint() orelse 0});
            const cells: f32 = @floatFromInt(if (look == .emoji) 2 else width_of(c));
            if (cells == 0) continue;
            if (c != ' ') self.draw(c, left, y, cells, color, .{ .look = look });
            left += cells * self.cell_width;
        }
    }

    /// 一覧に見本を1つ出す。半角のものも、端末で右隣が空白のときと同じ大きさにする
    pub fn drawSample(self: *Fonts, c: u21, x: f32, y: f32, color: u32) void {
        const cells = @max(1, width_of(c));
        self.draw(c, x, y, @floatFromInt(cells), color, .{ .widen = cells == 1 });
    }

    /// 幅 width に収まる所までのバイト数。少なくとも1文字
    pub fn fit(self: *const Fonts, text: []const u8, width: f32) usize {
        const view = std.unicode.Utf8View.init(text) catch return text.len;
        var it = view.iterator();
        var used: f32 = 0;
        var end: usize = 0;
        while (it.nextCodepoint()) |c| : (end = it.i) {
            used += @as(f32, @floatFromInt(width_of(c))) * self.cell_width;
            if (used > width and end > 0) return end;
        }
        return text.len;
    }

    /// 1行の文字列。右の端 limit までに入らなければ、終わりを「…」にする
    pub fn drawTextCut(self: *Fonts, text: []const u8, x: f32, y: f32, limit: f32, color: u32) void {
        const view = std.unicode.Utf8View.init(text) catch return;
        var it = view.iterator();
        var right = x;
        var cut: usize = 0; // 「…」を後ろに置ける所
        var cut_right = x;
        while (it.nextCodepoint()) |c| {
            right += @as(f32, @floatFromInt(width_of(c))) * self.cell_width;
            if (right > limit) {
                self.drawText(text[0..cut], x, y, limit, color);
                if (cut_right + self.cell_width <= limit) self.draw('…', cut_right, y, 1, color, .{});
                return;
            }
            if (right + self.cell_width <= limit) {
                cut = it.i;
                cut_right = right;
            }
        }
        self.drawText(text, x, y, limit, color);
    }

    /// 1行の文字列。右の端 limit を越えたら切る
    pub fn drawText(self: *Fonts, text: []const u8, x: f32, y: f32, limit: f32, color: u32) void {
        const view = std.unicode.Utf8View.init(text) catch return;
        var it = view.iterator();
        var left = x;
        while (it.nextCodepoint()) |c| {
            const cells: f32 = @floatFromInt(width_of(c));
            if (cells == 0) continue;
            if (left + cells * self.cell_width > limit) return;
            if (c != ' ') self.draw(c, left, y, cells, color, .{});
            left += cells * self.cell_width;
        }
    }
};

/// 絵文字の見た目の指定。後ろに付く、見えない文字で決まる
pub const EmojiLook = enum {
    auto,
    text,
    emoji,

    fn of(rest: []const u21) EmojiLook {
        for (rest) |c| switch (c) {
            0xFE0E => return .text,
            0xFE0F => return .emoji,
            else => {},
        };
        return .auto;
    }
};

/// 色付きで出すか。指定がなければ、全角の絵文字だけを色付きにする
fn inColor(c: u21, look: EmojiLook) bool {
    // 数字と記号は、囲みを付けて絵文字にするためのもの
    if (c < 0x80) return false;
    return switch (look) {
        .text => false,
        .emoji => true,
        .auto => switch (c) {
            // 全角だが、指定がなければ文字として扱う決まりのもの
            0x3030, 0x303D, 0x3297, 0x3299, 0x1F202, 0x1F237 => false,
            else => width_of(c) == 2,
        },
    };
}

test inColor {
    const testing = std.testing;
    for ([_]u21{ '😀', '✅', '🚀', 0x1F3FB }) |c| {
        try testing.expect(inColor(c, .auto));
        try testing.expect(!inColor(c, .of(&.{0xFE0E})));
    }
    for ([_]u21{ '❤', '⚠', '☀', '©', 0x3297 }) |c| {
        try testing.expect(!inColor(c, .of(&.{})));
        try testing.expect(inColor(c, .of(&.{0xFE0F})));
    }
    try testing.expect(!inColor('1', .of(&.{ 0xFE0F, 0x20E3 })));
}

/// 右隣が空白のとき、2セルに広げて描く文字。絵文字、記号、アイコン。
/// 文字は、続け書きの途中で大きさが変わるとおかしいので広げない。区切りの形は、背景の継ぎ目に合わせてある
fn canWiden(c: u21) bool {
    if (box_drawing.covers(c)) return false;
    return switch (c) {
        0xA9, 0xAE, 0x203C, 0x2049 => true,
        0x2100...0x2BFF, 0xE000...0xE0AF, 0xE0D8...0xF8FF, 0x1F000...0x1FAFF, 0xF0000...0x10FFFD => width_of(c) == 1 and c != core.image_placeholder,
        else => false,
    };
}

test canWiden {
    const testing = std.testing;
    for ([_]u21{ '❤', '⚠', '☀', '©', '→', '①', 0xF115, 0xE0A0, 0xF0001 }) |c| try testing.expect(canWiden(c));
    for ([_]u21{ 'a', 'α', 'я', '…', '─', '█', '😀', 0xE0B0, 0xE0B4, core.image_placeholder }) |c| try testing.expect(!canWiden(c));
}

/// かなと、重ねる濁点か半濁点を1文字にしたもの。描くときだけ使い、中身は変えない
fn voicedKana(base: u21, mark: u21) ?u21 {
    if (mark != 0x3099 and mark != 0x309A) return null;
    if (mark == 0x3099) switch (base) {
        'ワ'...'ヲ' => return base + ('ヷ' - 'ワ'),
        else => {},
    };
    const shift: u21 = if (base >= 'ァ' and base <= 'ヾ') 'ァ' - 'ぁ' else 0;
    const kana = base - shift;
    const voiced: u21 = switch (kana) {
        'は', 'ひ', 'ふ', 'へ', 'ほ' => if (mark == 0x309A) kana + 2 else kana + 1,
        'か', 'き', 'く', 'け', 'こ', 'さ', 'し', 'す', 'せ', 'そ', 'た', 'ち', 'つ', 'て', 'と', 'ゝ' => kana + 1,
        'う' => 'ゔ',
        else => return null,
    };
    if (mark == 0x309A and (kana < 'は' or kana > 'ほ')) return null;
    return voiced + shift;
}

/// 前の文字に重ねて描くか。見えない文字に目印の字形を持つフォントがある。
/// 囲み記号（キーの絵文字など）は、フォントが違うと隣の文字にはみ出す
fn drawsOver(c: u21) bool {
    return switch (c) {
        0x200B...0x200F, 0x2060...0x206F, 0xFE00...0xFE0F, 0xE0000...0xE0FFF => false,
        0x20DD...0x20E0, 0x20E2...0x20E4 => false,
        else => true,
    };
}

test voicedKana {
    const testing = std.testing;
    for ([_][3]u21{
        .{ 'か', 0x3099, 'が' },
        .{ 'つ', 0x3099, 'づ' },
        .{ 'は', 0x3099, 'ば' },
        .{ 'ほ', 0x309A, 'ぽ' },
        .{ 'ト', 0x3099, 'ド' },
        .{ 'ヘ', 0x309A, 'ペ' },
        .{ 'ウ', 0x3099, 'ヴ' },
        .{ 'ヲ', 0x3099, 'ヺ' },
        .{ 'ゝ', 0x3099, 'ゞ' },
        .{ 'ヽ', 0x3099, 'ヾ' },
    }) |case| try testing.expectEqual(case[2], voicedKana(case[0], case[1]).?);
    for ([_][2]u21{ .{ 'あ', 0x3099 }, .{ 'か', 0x309A }, .{ 'a', 0x3099 }, .{ 'か', 0x301 }, .{ 'っ', 0x3099 } }) |case|
        try testing.expectEqual(null, voicedKana(case[0], case[1]));
}

/// 罫線の描き先
const Ink = struct {
    color: u32,

    pub fn rect(self: Ink, x0: f32, y0: f32, x1: f32, y1: f32, alpha: f32) void {
        const a: u32 = @intFromFloat(@round(alpha * 255));
        im.im_rect(x0, y0, x1, y1, self.color & 0x00FFFFFF | a << 24);
    }
};

pub const Cursor = struct {
    line: u64,
    col: u16,
    shape: core.CursorShape,
    focused: bool,
    /// null なら文字の色
    color: ?Rgb = null,
};

const Look = struct {
    fg: Rgb,
    bg: Rgb,

    fn of(colors: *const Colors, pen: core.Pen, reverse: bool) Look {
        var look: Look = .{ .fg = resolve(colors, pen.fg, colors.foreground), .bg = resolve(colors, pen.bg, colors.background) };
        if (pen.reverse != reverse) std.mem.swap(Rgb, &look.fg, &look.bg);
        if (pen.faint) look.fg = mix(look.fg, look.bg);
        return look;
    }
};

/// マウスが指している URL。下線を引く
pub const Hover = struct { range: ?selection.Range, link: u16 };

/// top は一番上に見せる行の番号
pub fn draw(fonts: *Fonts, colors: *const Colors, grid: *const Grid, top: u64, x: f32, y: f32, reverse: bool, cursor: ?Cursor, selected: ?selection.Range, found: []const selection.Range, hover: ?Hover, images: ImageView) void {
    const cw = fonts.cell_width;
    const ch = fonts.cell_height;
    images.draw(.behind_background);
    // 背景を先に全部塗る。字形はセルから少しはみ出すことがあり、画像は背景と文字の間にも入る
    for (0..grid.size.rows) |row| {
        const number = top + row;
        const line = grid.line(number) orelse continue;
        const y0 = y + @as(f32, @floatFromInt(row)) * ch;
        const chosen = if (selected) |r| selection.columns(grid, r, number) else null;
        var start: usize = 0;
        while (start < grid.size.cols) {
            const bg = Look.of(colors, line.get(start).pen, reverse).bg;
            var end = start + 1;
            while (end < grid.size.cols and std.meta.eql(Look.of(colors, line.get(end).pen, reverse).bg, bg)) end += 1;
            if (!std.meta.eql(bg, if (reverse) colors.foreground else colors.background)) {
                im.im_rect(x + @as(f32, @floatFromInt(start)) * cw, y0, x + @as(f32, @floatFromInt(end)) * cw, y0 + ch, pack(bg));
            }
            start = end;
        }
        for (found) |r| if (selection.columns(grid, r, number)) |c| {
            im.im_rect(x + @as(f32, @floatFromInt(c.from)) * cw, y0, x + @as(f32, @floatFromInt(c.to)) * cw, y0 + ch, pack(colors.search));
        };
        if (chosen) |c| {
            im.im_rect(x + @as(f32, @floatFromInt(c.from)) * cw, y0, x + @as(f32, @floatFromInt(c.to)) * cw, y0 + ch, pack(chosen_back));
        }
    }
    images.draw(.behind_text);
    image_view.drawPlaceholders(images, grid);
    const tint: Tint = .{ .colors = colors, .grid = grid, .selected = selected, .found = found, .images = images };
    tint.draw(.behind_text);
    // 画像はカーソルも隠すので、重なるときは後でもう一度描く
    var covered: ?struct { cell: CursorCell, glyph: ?Glyph = null } = null;
    defer {
        images.draw(.front);
        tint.draw(.front);
        if (covered) |c| {
            c.cell.draw();
            // 四角で塗ったときだけ、その上の文字も戻す
            if (c.glyph) |g| if (c.cell.filled()) g.draw(fonts);
        }
    }
    for (0..grid.size.rows) |row| {
        const number = top + row;
        const line = grid.line(number) orelse continue;
        const y0 = y + @as(f32, @floatFromInt(row)) * ch;
        const chosen = if (selected) |r| selection.columns(grid, r, number) else null;
        const pointed = if (hover) |h| if (h.range) |r| selection.columns(grid, r, number) else null else null;
        for (0..grid.size.cols) |col| {
            const view = line.get(col);
            if (view.width == 0) continue;
            const x0 = x + @as(f32, @floatFromInt(col)) * cw;
            const cells: f32 = @floatFromInt(view.width);
            const look = Look.of(colors, view.pen, reverse);
            var color = look.fg;
            const inside = if (chosen) |c| col >= c.from and col < c.to else false;
            if (inside) {
                // 元の色のままでは、地の色に沈むことがある
                color = accent_ink;
            } else if (view.pen.reverse != reverse) {
                for (found) |r| if (selection.columns(grid, r, number)) |c| if (col >= c.from and col < c.to) {
                    color = look.bg;
                };
            }
            if (cursor) |cur| if (cur.line == number and (cur.col == col or cur.col + 1 == col + view.width)) {
                const c = pack(cur.color orelse if (reverse) colors.background else colors.foreground);
                const cell: CursorCell = .{ .x0 = x0, .y0 = y0, .x1 = x0 + cells * cw, .y1 = y0 + ch, .color = c, .shape = if (cur.focused) cur.shape else null };
                cell.draw();
                if (cell.filled()) color = if (inside) accent_ink else if (reverse) colors.foreground else colors.background;
                if (images.covers(.front, row, col, view.width)) covered = .{ .cell = cell };
            };
            var pen = view.pen;
            const linked = if (hover) |h| h.link != 0 and pen.link == h.link else false;
            if (linked or (if (pointed) |c| col >= c.from and col < c.to else false)) pen.underline = .single;
            drawDecoration(fonts, colors, pen, x0, y0, cells * cw, color);
            // 画像の目印は、画像がなくても空白に見せる
            if (view.char <= ' ' or view.pen.conceal or view.char == core.image_placeholder) continue;
            var rest = view.rest;
            var char = view.char;
            const widen = widen: {
                if (view.width != 1 or col + 1 >= grid.size.cols or !canWiden(char)) break :widen false;
                const next = line.get(col + 1);
                if (next.width != 1 or next.char > ' ' or next.rest.len > 0) break :widen false;
                // カーソルや背景の境目にかかると、字の半分が見えなくなる
                if (cursor) |cur| if (cur.line == number and (cur.col == col or cur.col == col + 1)) break :widen false;
                if (inside != (if (chosen) |c| col + 1 >= c.from and col + 1 < c.to else false)) break :widen false;
                if (!inside and !std.meta.eql(look.fg, color)) break :widen false;
                break :widen std.meta.eql(Look.of(colors, next.pen, reverse).bg, look.bg);
            };
            // 日本語のフォントの多くは、重ねるための濁点を持たない
            if (rest.len > 0) if (voicedKana(char, rest[0])) |kana| {
                char = kana;
                rest = rest[1..];
            };
            const glyph: Glyph = .{
                .char = char,
                .rest = rest,
                .x = x0,
                .y = y0,
                .cells = cells,
                .color = pack(color),
                .style = .{ .bold = view.pen.bold, .italic = view.pen.italic, .faint = view.pen.faint and !inside, .look = .of(view.rest), .widen = widen },
            };
            glyph.draw(fonts);
            if (cursor) |cur| if (cur.line == number and (cur.col == col or cur.col + 1 == col + view.width)) {
                if (covered) |*c| c.glyph = glyph;
            };
        }
    }
}

/// 画像に隠れた選択と検索の色を、画像が透けて見えるように重ねる
const Tint = struct {
    colors: *const Colors,
    grid: *const Grid,
    selected: ?selection.Range,
    found: []const selection.Range,
    images: ImageView,

    const alpha = 0x99000000;

    fn draw(self: Tint, band: image_view.Band) void {
        if (self.images.layer.placements.items.len == 0 and self.images.layer.virtuals.items.len == 0) return;
        for (self.found) |r| self.range(band, r, self.colors.search);
        if (self.selected) |r| self.range(band, r, chosen_back);
    }

    fn range(self: Tint, band: image_view.Band, r: selection.Range, rgb: Rgb) void {
        for (0..self.grid.size.rows) |row| {
            const line = self.grid.line(self.images.top + row) orelse continue;
            const c = selection.columns(self.grid, r, self.images.top + row) orelse continue;
            var start: usize = c.from;
            while (start < c.to) {
                const on = self.over(band, line, row, start);
                var end = start + 1;
                while (end < c.to and self.over(band, line, row, end) == on) end += 1;
                if (on) {
                    const y = self.images.y + @as(f32, @floatFromInt(row)) * self.images.cell_height;
                    im.im_rect(
                        self.images.x + @as(f32, @floatFromInt(start)) * self.images.cell_width,
                        y,
                        self.images.x + @as(f32, @floatFromInt(end)) * self.images.cell_width,
                        y + self.images.cell_height,
                        pack(rgb) & 0x00FFFFFF | alpha,
                    );
                }
                start = end;
            }
        }
    }

    fn over(self: Tint, band: image_view.Band, line: anytype, row: usize, col: usize) bool {
        if (band == .behind_text and line.get(col).char == core.image_placeholder) return true;
        return self.images.covers(band, row, col, 1);
    }
};

const Glyph = struct {
    char: u21,
    rest: []const u21,
    x: f32,
    y: f32,
    cells: f32,
    color: u32,
    style: Fonts.Style,

    fn draw(self: Glyph, fonts: *Fonts) void {
        fonts.draw(self.char, self.x, self.y, self.cells, self.color, self.style);
        for (self.rest) |c| if (drawsOver(c) and fonts.has(c)) fonts.draw(c, self.x, self.y, self.cells, self.color, .{ .bold = self.style.bold, .italic = self.style.italic, .look = .text });
    }
};

const CursorCell = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    color: u32,
    /// null は、キーを受けていないときの枠だけの形
    shape: ?core.CursorShape,

    fn filled(self: CursorCell) bool {
        return if (self.shape) |s| s == .block else false;
    }

    fn draw(self: CursorCell) void {
        if (self.shape) |s| switch (s) {
            .block => im.im_rect(self.x0, self.y0, self.x1, self.y1, self.color),
            .underline => im.im_rect(self.x0, self.y1 - 2, self.x1, self.y1, self.color),
            .bar => im.im_rect(self.x0, self.y0, self.x0 + 2, self.y1, self.color),
        } else {
            im.im_rect(self.x0, self.y0, self.x1, self.y0 + 1, self.color);
            im.im_rect(self.x0, self.y1 - 1, self.x1, self.y1, self.color);
            im.im_rect(self.x0, self.y0, self.x0 + 1, self.y1, self.color);
            im.im_rect(self.x1 - 1, self.y0, self.x1, self.y1, self.color);
        }
    }
};

fn drawDecoration(fonts: *const Fonts, colors: *const Colors, pen: core.Pen, x: f32, y: f32, w: f32, fg: Rgb) void {
    const line = struct {
        fn f(x0: f32, y0: f32, len: f32, color: Rgb) void {
            im.im_rect(x0, y0, x0 + len, y0 + 1, pack(color));
        }
    }.f;
    const base = y + @min(fonts.ascent + 2, fonts.cell_height - 2);
    const color = resolve(colors, pen.underline_color, fg);
    switch (pen.underline) {
        .none => {},
        .single => line(x, base, w, color),
        .double => {
            line(x, base - 1, w, color);
            line(x, base + 1, w, color);
        },
        // 波線は、短い段差で代える
        .curly, .dotted, .dashed => {
            const step: f32 = if (pen.underline == .dashed) 3 else 2;
            var i: f32 = 0;
            while (i < w) : (i += step * 2) {
                line(x + i, base, @min(step, w - i), color);
                if (pen.underline == .curly and i + step < w) line(x + i + step, base + 1, @min(step, w - i - step), color);
            }
        },
    }
    if (pen.strike) line(x, y + @round(fonts.ascent - fonts.text_ascent * 0.35), w, fg);
    if (pen.overline) line(x, y, w, fg);
}
