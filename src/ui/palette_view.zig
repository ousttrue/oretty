//! コマンドパレットを描き、押されたものを返す。

const std = @import("std");
const im = @import("imshim.zig");
const settings_view = @import("settings_view.zig");
const Palette = @import("../app/palette.zig").Palette;
const Keymap = @import("../app/keymap.zig").Keymap;

pub const Shown = struct {
    close: bool = false,
    /// 押された行
    clicked: ?usize = null,
    /// キーを変えるボタンの行
    assign: ?usize = null,
    area: im.Area = .{},
    /// 打っている欄
    field: im.Area = .{},
};

/// セル単位の横の位置
const name_col = 45;
const key_col = 64;
const cols = 82;

pub fn draw(palette: *Palette, keymap: *const Keymap, cell_width: f32, cell_height: f32) Shown {
    var out: Shown = .{};
    out.close = !im.im_panel_begin("コマンド###palette", cell_width * cols, cell_height * 24, 0.1, &out.area);
    defer im.im_panel_end();
    im.im_row_begin(-1, false, false);
    _ = im.im_field("", 0, 0, cell_width * (cols - 1), false, &out.field);
    im.im_row_end();
    im.im_scroll_begin(cell_height * 1.6);
    for (palette.matches(), 0..) |action, i| {
        const selected = i == palette.selected;
        im.im_row_begin(@intCast(i), selected, selected and palette.reveal);
        defer im.im_row_end();
        const text = action.description();
        var area: im.Area = .{};
        if (im.im_field(text.ptr, text.len, settings_view.text_color, cell_width * (key_col - 1), true, &area)) out.clicked = i;
        im.im_column(cell_width * name_col);
        im.im_text(@tagName(action).ptr, @tagName(action).len, settings_view.dim_color);
        var buf: [64]u8 = undefined;
        const key: [:0]const u8 = if (selected and palette.capturing)
            "キーを押す…"
        else if (keymap.find(.global, action)) |chord|
            std.fmt.bufPrintSentinel(&buf, "{f}", .{chord}, 0) catch "?"
        else
            "+";
        im.im_column(cell_width * key_col);
        if (im.im_button(key)) out.assign = i;
    }
    palette.reveal = false;
    im.im_scroll_end();
    drawFooter(palette, keymap);
    return out;
}

fn drawFooter(palette: *Palette, keymap: *const Keymap) void {
    var buf: [256]u8 = undefined;
    if (palette.capturing) {
        var writer: std.Io.Writer = .fixed(&buf);
        writeCapture(&writer, keymap) catch {};
        return im.im_text(writer.buffered().ptr, writer.buffered().len, settings_view.warn_color);
    }
    if (palette.message.items.len > 0) return im.im_text(palette.message.items.ptr, palette.message.items.len, settings_view.warn_color);
    settings_view.drawHint(&palette.editor, if (palette.count == 0) "合うものがありません" else "文字を打って絞り込み、決定すると実行します。右のキーを押すと変えられます");
}

fn writeCapture(w: *std.Io.Writer, keymap: *const Keymap) !void {
    try w.writeAll("割り当てるキーを押してください");
    if (keymap.find(.key_capture, .@"key_capture.cancel")) |chord| try w.print("  やめる: {f}", .{chord});
    if (keymap.find(.key_capture, .@"key_capture.clear")) |chord| try w.print("  外す: {f}", .{chord});
}
