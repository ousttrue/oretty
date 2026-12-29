//! コピーモードであることを示す枠と札、履歴の中の位置を示すスクロールバーを描く。

const std = @import("std");
const im = @import("imshim.zig");
const grid_view = @import("grid_view.zig");
const Fonts = grid_view.Fonts;
const Area = @import("../app/tabs.zig").Area;
const Pane = @import("../app/pane.zig").Pane;
const CopyMode = @import("../app/copy_mode.zig").CopyMode;
const narrow = @import("../vt/width.zig").narrow;

pub const accent: grid_view.Rgb = .{ 0xFF, 0x9F, 0x30 };
const accent_color = 0xFF309FFF;
const badge_text = 0xFF101418;
const border = 3;

/// row はカーソルのある行
pub fn draw(fonts: *Fonts, pane: *const Pane, copy: *const CopyMode, area: Area, row: u16) void {
    const x0: f32, const y0: f32 = .{ @floatCast(area.x), @floatCast(area.y) };
    const x1 = x0 + @as(f32, @floatCast(area.width));
    const y1 = y0 + @as(f32, @floatCast(area.height));
    im.im_rect(x0, y0, x1, y0 + border, accent_color);
    im.im_rect(x0, y1 - border, x1, y1, accent_color);
    im.im_rect(x0, y0, x0 + border, y1, accent_color);
    im.im_rect(x1 - border, y0, x1, y1, accent_color);

    const at = copy.cursor(pane) orelse return;
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, " {s}  {d}/{d}{s} ", .{
        switch (copy.select) {
            .none => "コピーモード",
            .char => "文字選択",
            .line => "行選択",
            .block => "矩形選択",
        },
        at.line - pane.grid.oldest() + 1,
        pane.grid.end() - pane.grid.oldest(),
        switch (copy.notice) {
            .none => "",
            .missing => "  見つかりません",
            .oldest => "  これより前にはありません",
            .newest => "  これより後にはありません",
        },
    }) catch return;
    var cells: f32 = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| cells += @floatFromInt(narrow(c));
    const width = cells * fonts.cell_width;
    const height = fonts.cell_height + 2 * border;
    const left = @max(x0, x1 - barWidth() - width);
    // 欄は、カーソルが一番上にあれば下に、一番下にあれば上に出る。札は、カーソルと欄のどちらにも重ねない
    const top = if (row < 2) y1 - height - (if (copy.field != null) fonts.cell_height else 0) else if (copy.field != null and row + 1 == pane.grid.size.rows) y0 + fonts.cell_height + border else y0;
    im.im_rect(left, top, left + width, top + height, accent_color);
    fonts.drawText(text, left, top + border, x1, badge_text);
}

fn barWidth() f32 {
    return 10;
}

/// strong はコピーモードの色で描く
pub fn drawScrollbar(pane: *const Pane, area: Area, strong: bool) void {
    const grid = &pane.grid;
    const total: f64 = @floatFromInt(grid.end() - grid.oldest());
    const rows: f64 = @floatFromInt(grid.size.rows);
    if (total <= rows) return;
    const thumb = @max(24, area.height * rows / total);
    const above: f64 = @floatFromInt(pane.visibleTop() - grid.oldest());
    const y: f32 = @floatCast(area.y + (area.height - thumb) * above / (total - rows));
    const x1: f32 = @floatCast(area.x + area.width);
    const x0 = x1 - barWidth();
    im.im_rect(x0, @floatCast(area.y), x1, @floatCast(area.y + area.height), 0xFF383430);
    im.im_rect(x0 + 2, y, x1 - 1, y + @as(f32, @floatCast(thumb)), if (strong) accent_color else 0xFFA09890);
}
