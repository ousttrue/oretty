//! 設定画面を描き、押されたものを返す。

const std = @import("std");
const im = @import("imshim.zig");
const grid_view = @import("grid_view.zig");
const schemes = @import("../app/schemes.zig");
const Fonts = @import("grid_view.zig").Fonts;
const skk_view = @import("skk_view.zig");
const settings_mod = @import("../app/settings.zig");
const Settings = settings_mod.Settings;
const Row = settings_mod.Row;
const Rows = settings_mod.Rows;
const Composer = @import("../app/composer.zig").Composer;
const config_mod = @import("../app/config.zig");
const Config = config_mod.Config;
const Value = config_mod.Value;
const narrow = @import("../vt/width.zig").narrow;

pub const Event = union(enum) {
    none,
    close,
    update,
    /// row を選んでから行う
    edit: Row,
    reset: Row,
    /// フォントの一覧の、何番目か
    pick: usize,
    /// 配色の一覧の何番目かを、決めずに試す
    try_choice: usize,
    /// 一覧をやめる
    back,
    step: struct { row: Row, up: bool },
    choose: struct { row: Row, value: Value },
};

pub const Shown = struct {
    event: Event = .none,
    /// ウィンドウの範囲
    area: im.Area = .{},
    /// 打っている欄。見えていなければ幅が 0
    field: im.Area = .{},
};

pub const text_color = 0xFFF0F0F0;
pub const dim_color = 0xFFB8A8A0;
pub const warn_color = 0xFF80C8FF;

/// セル単位の横の位置
const value_col = 32;
const field_cols = 38;
const reset_col = value_col + field_cols + 1;

pub const About = struct {
    version: []const u8,
    /// 更新のボタン。null なら出さない
    button: ?[*:0]const u8,
};

/// config は、今使っている設定
pub fn draw(settings: *Settings, config: *const Config, about: About, cell_width: f32, cell_height: f32) Shown {
    var out: Shown = .{};
    settings.fit(config);
    if (settings.choosingScheme()) return drawSchemes(settings, settings.picking.?, cell_width, cell_height);
    if (!im.im_panel_begin("設定###settings", cell_width * (reset_col + 7), cell_height * 32, 0.5, &out.area)) out.event = .close;
    defer im.im_panel_end();
    im.im_scroll_begin(cell_height * 1.6);
    if (settings.picking) |at| {
        drawFonts(settings, at, cell_width, &out);
        settings.reveal = false;
        im.im_scroll_end();
        drawFooter(settings);
        return out;
    }
    var rows: Rows = .{ .config = config };
    var section: []const u8 = "";
    var id: c_int = 0;
    while (rows.next()) |row| : (id += 1) {
        const its = config_mod.sectionOf(row.setting);
        if (!std.mem.eql(u8, its, section)) {
            section = its;
            im.im_heading(if (std.mem.eql(u8, its, "font")) "フォント" else if (std.mem.eql(u8, its, "padding")) "余白（画素）" else if (std.mem.eql(u8, its, "colors")) "色" else if (std.mem.eql(u8, its, "terminal")) "端末（次に開くタブから）" else "SKK");
        }
        const selected = std.meta.eql(row, settings.selected);
        im.im_row_begin(id, selected and settings.active, selected and settings.reveal);
        defer im.im_row_end();
        drawRow(settings, config, row, selected, cell_width, &out);
    }
    im.im_heading("版");
    im.im_row_begin(id, false, false);
    im.im_text(about.version.ptr, about.version.len, text_color);
    if (about.button) |name| {
        im.im_column(cell_width * 50);
        if (im.im_button(name)) out.event = .update;
    }
    im.im_row_end();
    settings.reveal = false;
    im.im_scroll_end();
    drawFooter(settings);
    return out;
}

fn drawFonts(settings: *Settings, at: usize, cell_width: f32, out: *Shown) void {
    im.im_heading("導入済みの等幅フォント");
    for (0..settings.choiceCount()) |i| {
        im.im_row_begin(@intCast(i), i == at and settings.active, i == at and settings.reveal);
        defer im.im_row_end();
        const choice = settings.choiceAt(i);
        const text = switch (choice) {
            .default => settings_mod.placeholder(.{ .setting = .@"font.family" }),
            .type_name => "名前を打つ…",
            .name => |name| name,
        };
        var area: im.Area = .{};
        if (im.im_field(text.ptr, text.len, if (choice == .name) text_color else dim_color, cell_width * (value_col + field_cols), true, &area)) out.event = .{ .pick = i };
        if (i == 0) {
            im.im_column(cell_width * reset_col);
            if (im.im_button("戻る")) out.event = .back;
        }
    }
}

/// 右端に出す配色の一覧。選んでいるものは、端末にもう反映されている
fn drawSchemes(settings: *Settings, at: usize, cell_width: f32, cell_height: f32) Shown {
    const name_cols = 18;
    const swatch_cols = 2;
    var out: Shown = .{};
    im.im_side_begin("配色###schemes", cell_width * (name_cols + swatch_cols * 8 + 4), &out.area);
    defer im.im_panel_end();
    im.im_heading(if (settings.tab == null) "配色" else "このタブだけの配色");
    im.im_scroll_begin(cell_height * 4.5);
    for (0..settings.choiceCount()) |i| {
        im.im_row_begin(@intCast(i), i == at and settings.active, i == at and settings.reveal);
        defer im.im_row_end();
        const choice = settings.choiceAt(i);
        const name = if (choice == .name) choice.name else "自動（規則か設定）";
        var area: im.Area = .{};
        if (im.im_field(name.ptr, name.len, text_color, cell_width * name_cols, true, &area)) out.event = .{ .try_choice = i };
        if (choice != .name) continue;
        // 背景、文字、ANSI の 1 から 6 番
        const scheme = schemes.get(std.meta.stringToEnum(schemes.Name, name).?);
        for ([_]grid_view.Rgb{ scheme.background, scheme.foreground } ++ scheme.ansi[1..7].*, 0..) |c, k| {
            im.im_column(cell_width * @as(f32, @floatFromInt(name_cols + swatch_cols * k)));
            im.im_swatch(grid_view.pack(c), cell_width * swatch_cols);
        }
    }
    settings.reveal = false;
    im.im_scroll_end();
    const hint = "選ぶと、その場で試せます";
    im.im_text(hint, hint.len, dim_color);
    im.im_row_begin(-1, false, false);
    defer im.im_row_end();
    if (im.im_button("決定")) out.event = .{ .pick = at };
    im.im_column(cell_width * 10);
    if (im.im_button("やめる")) out.event = .back;
    return out;
}

fn drawRow(settings: *Settings, config: *const Config, row: Row, selected: bool, cell_width: f32, out: *Shown) void {
    const value = config.get(row.setting);
    const first = (row.item orelse 0) == 0;
    const name = if (first) settings_mod.label(row.setting) else " ";
    im.im_text(name.ptr, name.len, text_color);
    im.im_column(cell_width * value_col);

    const editing = selected and settings.editor != null;
    var buf: [64]u8 = undefined;
    switch (value) {
        .boolean => |on| if (im.im_check(on)) {
            out.event = .{ .step = .{ .row = row, .up = !on } };
        },
        .choice => |now| if (row.setting == .@"colors.scheme") {
            drawField(row, now, text_color, cell_width * field_cols, editing, out);
        } else for (config_mod.choicesOf(row.setting), 0..) |choice, i| {
            if (i > 0) im.im_column(cell_width * @as(f32, @floatFromInt(value_col + 9 * i)));
            var label: [16]u8 = undefined;
            const text = std.fmt.bufPrintSentinel(&label, "{s}", .{settings_mod.choiceLabel(choice)}, 0) catch unreachable;
            if (im.im_choice(text, std.mem.eql(u8, choice, now))) out.event = .{ .choose = .{ .row = row, .value = .{ .choice = choice } } };
        },
        .integer, .number => {
            const text = switch (value) {
                .integer => |n| std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable,
                .number => |n| std.fmt.bufPrint(&buf, "{d}", .{n}) catch "?",
                else => unreachable,
            };
            drawField(row, text, text_color, cell_width * 12, editing, out);
            im.im_column(cell_width * (value_col + 13));
            if (im.im_button("-")) out.event = .{ .step = .{ .row = row, .up = false } };
            im.im_column(cell_width * (value_col + 17));
            if (im.im_button("+")) out.event = .{ .step = .{ .row = row, .up = true } };
        },
        .color => |c| {
            const shown = settings_mod.colorOf(config, row.setting);
            const text = config_mod.colorText(shown);
            drawField(row, &text, if (c != null) text_color else dim_color, cell_width * 12, editing, out);
            im.im_column(cell_width * (value_col + 13));
            im.im_swatch(grid_view.pack(shown), cell_width * 7);
        },
        .text, .list => {
            const text = settings_mod.textOf(config, row);
            const shown = if (text.len > 0) text else settings_mod.placeholder(row);
            drawField(row, shown, if (text.len > 0) text_color else dim_color, cell_width * field_cols, editing, out);
        },
    }

    const item = value == .list and row.item.? < value.list.len;
    if (!item and value.eql(config_mod.defaultOf(row.setting))) return;
    im.im_column(cell_width * reset_col);
    if (im.im_button(if (item) "消す" else "既定")) out.event = .{ .reset = row };
}

fn drawField(row: Row, text: []const u8, color: u32, width: f32, editing: bool, out: *Shown) void {
    var area: im.Area = .{};
    if (im.im_field(text.ptr, if (editing) 0 else text.len, color, width, false, &area)) out.event = .{ .edit = row };
    if (editing) out.field = area;
}

fn drawFooter(settings: *Settings) void {
    var text: []const u8 = "変えると、すぐ config.toml に保存します。キーは、コマンドパレットで変えます";
    var color: u32 = dim_color;
    if (settings.message.items.len > 0) {
        text = settings.message.items;
        color = warn_color;
    } else if (settings.picking != null) {
        text = "選ぶと、すぐ反映して保存します";
    } else if (settings.editor) |*editor| {
        return drawHint(editor, "決定すると保存します。並びの中の1つを空にすると、消えます");
    }
    im.im_text(text.ptr, text.len, color);
}

/// SKK の知らせかモードを出す。なければ usual
pub fn drawHint(editor: *Composer, usual: []const u8) void {
    const view = editor.top().view();
    const said = skk_view.noticeText(view.notice);
    const mode = skk_view.label(&view);
    const text = if (said.len > 0) said else if (mode.len > 0) mode else usual;
    im.im_text(text.ptr, text.len, if (said.len > 0 or mode.len > 0) warn_color else dim_color);
}

/// 打っている欄を重ねる。すべてのウィンドウを描いた後で呼ぶ
pub fn drawEditor(editor: *Composer, config: *const Config, fonts: *Fonts, field: im.Area, screen_height: f32) void {
    if (field.width <= 0) return;
    const line = editor.topLine() orelse return;
    const view = editor.top().view();
    // 欄は、設定画面の文字の大きさで、行間を広げずに描く
    const line_height = fonts.line_height;
    const em = fonts.em;
    fonts.line_height = 1;
    fonts.setSize(fonts.panel.em);
    defer {
        fonts.line_height = line_height;
        fonts.setSize(em);
    }
    // 候補の一覧は、欄の下に出す。入らなければ上に出す
    const y = field.y + @round((field.height - fonts.cell_height) / 2);
    const above = @max(0, @floor(y / fonts.cell_height));
    const top = y - above * fonts.cell_height;
    skk_view.draw(fonts, .{
        .base = null,
        .line = .{ .prompt = editor.prompt(), .before = line.before(), .after = line.after() },
        .top = if (editor.top().enabled) &view else null,
    }, config.skk.candidate_keys, .{
        .x = field.x,
        .y = top,
        .cols = @intFromFloat(@max(2, @floor(field.width / fonts.cell_width))),
        .rows = @intFromFloat(@max(above + 1, @floor((screen_height - top) / fonts.cell_height))),
        .cursor = null,
        .status = false,
        .line_row = @intFromFloat(above),
        .width = narrow,
    });
}
