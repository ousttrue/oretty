//! 絵文字とアイコンの一覧を描き、押されたものを返す。

const std = @import("std");
const im = @import("imshim.zig");
const settings_view = @import("settings_view.zig");
const Fonts = @import("grid_view.zig").Fonts;
const Picker = @import("../app/glyphs.zig").Picker;

pub const Shown = struct {
    close: bool = false,
    /// 押された行
    clicked: ?usize = null,
    area: im.Area = .{},
    /// 打っている欄
    field: im.Area = .{},
};

/// セル単位の横の位置
const name_col = 5;
const names_col = 34;
const code_col = 72;
const cols = 82;

pub fn draw(picker: *Picker, fonts: *Fonts) Shown {
    const cell_width = fonts.panel.cell_width;
    const cell_height = fonts.panel.text_height;
    var out: Shown = .{};
    out.close = !im.im_panel_begin("絵文字とアイコン###glyphs", cell_width * cols, cell_height * 24, 0.1, &out.area);
    defer im.im_panel_end();
    im.im_row_begin(-1, false, false);
    _ = im.im_field("", 0, 0, cell_width * (cols - 1), false, &out.field);
    im.im_row_end();
    im.im_scroll_begin(cell_height * 1.6);
    for (picker.shown(), 0..) |match, i| {
        const glyph = picker.catalog.items[match.index];
        const selected = i == picker.selected;
        im.im_row_begin(@intCast(i), selected, selected and picker.reveal);
        defer im.im_row_end();
        var row: im.Area = .{};
        if (im.im_field("", 0, 0, cell_width * (cols - 3), true, &row)) out.clicked = i;
        if (row.width <= 0) continue; // 見えていない
        drawRow(fonts, glyph.char, match.name, glyph.names, row);
    }
    picker.reveal = false;
    im.im_scroll_end();

    var buf: [128]u8 = undefined;
    const rest = picker.matches.items.len - picker.shown().len;
    settings_view.drawHint(&picker.editor, if (picker.matches.items.len == 0)
        "合うものがありません"
    else if (rest > 0)
        std.fmt.bufPrint(&buf, "文字を打って絞り込み、決定すると入れます（ほかに {d} 個）", .{rest}) catch unreachable
    else
        "文字を打って絞り込み、決定すると入れます");
    return out;
}

/// ImGui の文字では絵文字が白黒になるので、端末と同じ描き方をする
fn drawRow(fonts: *Fonts, char: u21, name: []const u8, names: []const u8, row: im.Area) void {
    im.im_canvas_begin();
    defer im.im_canvas_end();
    const line_height = fonts.line_height;
    const em = fonts.em;
    fonts.line_height = 1;
    fonts.setSize(fonts.panel.em);
    defer {
        fonts.line_height = line_height;
        fonts.setSize(em);
    }
    const w = fonts.cell_width;
    const y = row.y + @round((row.height - fonts.cell_height) / 2);
    fonts.drawSample(char, row.x + w, y, settings_view.text_color);
    fonts.drawTextCut(name, row.x + name_col * w, y, row.x + (names_col - 1) * w, settings_view.text_color);
    if (names.len > name.len) fonts.drawTextCut(names, row.x + names_col * w, y, row.x + (code_col - 1) * w, settings_view.dim_color);
    var buf: [16]u8 = undefined;
    const code = std.fmt.bufPrint(&buf, "U+{X:0>4}", .{char}) catch unreachable;
    fonts.drawTextCut(code, row.x + code_col * w, y, row.x + row.width, settings_view.dim_color);
}
