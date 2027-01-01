//! コピーモードであることを示す枠と札、履歴の中の位置を示すスクロールバーを描く。

const std = @import("std");
const im = @import("imshim.zig");
const grid_view = @import("grid_view.zig");
const Fonts = grid_view.Fonts;
const Area = @import("../app/tabs.zig").Area;
const CopyButtons = @import("../app/tabs.zig").CopyButtons;
const Pane = @import("../app/pane.zig").Pane;
const CopyMode = @import("../app/copy_mode.zig").CopyMode;
const narrow = @import("../vt/width.zig").narrow;
const copy_hints = @import("../app/copy_hints.zig");
const scrollbar = @import("../app/scrollbar.zig");
const Keymap = @import("../app/keymap.zig").Keymap;

pub const accent = grid_view.accent;
const accent_color = grid_view.pack(accent);
const badge_text = grid_view.pack(grid_view.accent_ink);
const button_color = 0xFF403020;
const button_text = 0xFFF0F0F0;
const hint_color = 0xF0302820;
const border = 3;

/// 札とボタンの範囲を返す。row はカーソルのある行
pub fn draw(fonts: *Fonts, pane: *const Pane, copy: *const CopyMode, area: Area, row: u16) CopyButtons {
    const x0: f32, const y0: f32 = .{ @floatCast(area.x), @floatCast(area.y) };
    const x1 = x0 + @as(f32, @floatCast(area.width));
    const y1 = y0 + @as(f32, @floatCast(area.height));
    im.im_rect(x0, y0, x1, y0 + border, accent_color);
    im.im_rect(x0, y1 - border, x1, y1, accent_color);
    im.im_rect(x0, y0, x0 + border, y1, accent_color);
    im.im_rect(x1 - border, y0, x1, y1, accent_color);

    const at = copy.cursor(pane) orelse return .{};
    var buf: [128]u8 = undefined;
    const kind = switch (copy.select) {
        .none => " コピーモード ",
        .char => " 文字選択 ",
        .line => " 行選択 ",
        .block => " 矩形選択 ",
    };
    var text: []const u8 = std.fmt.bufPrint(&buf, "{s} {d}/{d}{s} ", .{
        kind,
        at.line - pane.grid.oldest() + 1,
        pane.grid.end() - pane.grid.oldest(),
        switch (copy.notice) {
            .none => "",
            .missing => "  見つかりません",
            .oldest => "  これより前にはありません",
            .newest => "  これより後にはありません",
            .no_url => "  URL がありません",
            .no_prompt => "  プロンプトがありません",
            .no_output => "  出力がありません",
        },
    }) catch kind;
    const hints_label = " キー ";
    const copy_label = " コピー ";
    const cancel_label = " やめる ";
    const gap = 2;
    const buttons = widthOf(fonts, hints_label) + widthOf(fonts, copy_label) + widthOf(fonts, cancel_label) + 3 * gap;
    const right = x1 - barWidth(fonts);
    // 狭ければ、種類だけにする
    if (widthOf(fonts, text) + buttons > right - x0) text = kind;
    const width = widthOf(fonts, text) + buttons;
    const height = fonts.cell_height + 2 * border;
    const left = @max(x0, right - width);
    // 検索の欄は、普段は一番下に、カーソルが一番下にあれば一番上に出る。札は、カーソルと欄のどちらにも重ねない
    const top = if (row < 2)
        y1 - height - (if (copy.field != null) fonts.cell_height else 0)
    else if (copy.field != null and row + 1 == pane.grid.size.rows)
        y0 + fonts.cell_height + border
    else
        y0;
    im.im_rect(left, top, @min(left + width, x1), top + height, accent_color);
    var x = left;
    fonts.drawText(text, x, top + border, x1, badge_text);
    var out: CopyButtons = .{ .kind = .{ .x = x, .y = top, .width = widthOf(fonts, text), .height = height } };
    x += widthOf(fonts, text);
    out.hints = drawButton(fonts, hints_label, x, top, x1);
    x += widthOf(fonts, hints_label) + gap;
    out.copy = drawButton(fonts, copy_label, x, top, x1);
    x += widthOf(fonts, copy_label) + gap;
    out.cancel = drawButton(fonts, cancel_label, x, top, x1);
    return out;
}

/// 使えるキーを、画面の端に並べる。buttons は、先に描いた札の範囲
pub fn drawHints(fonts: *Fonts, pane: *const Pane, keymap: *const Keymap, area: Area, buttons: CopyButtons, row: u16) void {
    const rows = pane.grid.size.rows;
    const max: usize = @min(copy_hints.max_rows, rows / 6);
    const left = @as(f32, @floatCast(area.x)) + border + fonts.cell_width / 2;
    const right = @as(f32, @floatCast(area.x + area.width)) - barWidth(fonts);
    for (1..max + 1) |n| {
        // 普段は下。カーソルが隠れるなら上
        const below = row + n + 1 < rows;
        // 札と同じ側なら、札のある行は、その左だけを使う
        const badge_below = row < 2;
        const shared: ?usize = if (below != badge_below) null else if (below) n - 1 else 0;
        var limits: [copy_hints.max_rows]f32 = @splat(right);
        if (shared) |i| limits[i] = @as(f32, @floatCast(buttons.kind.x)) - fonts.cell_width;
        var widths: [copy_hints.max_rows]usize = undefined;
        for (&widths, limits) |*width, limit| width.* = @intFromFloat(@max(0, @floor((limit - left) / fonts.cell_width)));
        const layout: copy_hints.Layout = .init(keymap, widths[0..n]);
        if (!layout.complete and n < max) continue;

        const height = @as(f32, @floatFromInt(n)) * fonts.cell_height + 2 * border;
        const top: f32 = @floatCast(if (below) area.y + area.height - height else area.y);
        // 端の枠は隠さない
        for (0..n) |i| {
            const y0 = top + (if (i == 0 and below) 0 else border + @as(f32, @floatFromInt(i)) * fonts.cell_height);
            const y1 = top + (if (i + 1 == n and !below) height else border + @as(f32, @floatFromInt(i + 1)) * fonts.cell_height);
            im.im_rect(@floatCast(area.x + border), y0, if (shared == i) @floatCast(buttons.kind.x) else right, y1, hint_color);
        }
        for (layout.slice()) |*item| {
            const y = top + border + @as(f32, @floatFromInt(item.row)) * fonts.cell_height;
            fonts.drawText(item.keys(), left + @as(f32, @floatFromInt(item.col)) * fonts.cell_width, y, right, accent_color);
            fonts.drawText(item.label, left + @as(f32, @floatFromInt(item.label_col)) * fonts.cell_width, y, right, button_text);
        }
        return;
    }
}

fn drawButton(fonts: *Fonts, label: []const u8, x: f32, top: f32, limit: f32) Area {
    const width = widthOf(fonts, label);
    im.im_rect(x, top + 2, @min(x + width, limit), top + fonts.cell_height + 2 * border - 2, button_color);
    fonts.drawText(label, x, top + border, limit, button_text);
    return .{ .x = x, .y = top, .width = width, .height = fonts.cell_height + 2 * border };
}

pub fn widthOf(fonts: *const Fonts, text: []const u8) f32 {
    var cells: f32 = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| cells += @floatFromInt(narrow(c));
    return cells * fonts.cell_width;
}

fn barWidth(fonts: *const Fonts) f32 {
    return @floatCast(scrollbar.widthOf(fonts.cell_height));
}

/// strong はコピーモードの色で描く
pub fn drawScrollbar(bar: scrollbar.Bar, strong: bool) void {
    const x0: f32 = @floatCast(bar.track.x);
    const x1: f32 = @floatCast(bar.track.x + bar.track.width);
    const y0: f32 = @floatCast(bar.track.y);
    const y: f32 = @floatCast(bar.track.y + bar.top);
    im.im_rect(x0, y0, x1, y0 + @as(f32, @floatCast(bar.track.height)), 0xFF383430);
    im.im_rect(x0 + 2, y, x1 - 1, y + @as(f32, @floatCast(bar.height)), if (strong) accent_color else 0xFFA09890);
}
