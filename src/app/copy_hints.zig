//! コピーモードの間、画面の端に出すキーの一覧。今の割り当てから作り、入る所まで並べる。

const std = @import("std");
const Action = @import("action.zig").Action;
const Keymap = @import("keymap.zig").Keymap;
const narrow = @import("../vt/width.zig").narrow;

const Hint = struct { label: []const u8, actions: []const Action };

/// 入りきらなければ後ろから省くので、よく使うものを先に書く
const hints = [_]Hint{
    .{ .label = "文字選択", .actions = &.{.@"copy_mode.select"} },
    .{ .label = "行選択", .actions = &.{.@"copy_mode.select_line"} },
    .{ .label = "矩形選択", .actions = &.{.@"copy_mode.select_block"} },
    .{ .label = "コピー", .actions = &.{.@"copy_mode.copy"} },
    .{ .label = "出る", .actions = &.{.@"copy_mode.close"} },
    .{ .label = "一覧を隠す", .actions = &.{.@"copy_mode.toggle_hints"} },
    .{ .label = "移動", .actions = &.{ .@"copy_mode.left", .@"copy_mode.down", .@"copy_mode.up", .@"copy_mode.right" } },
    .{ .label = "検索", .actions = &.{ .@"copy_mode.search_backward", .@"copy_mode.search_forward" } },
    .{ .label = "次/逆", .actions = &.{ .@"copy_mode.search_next", .@"copy_mode.search_previous" } },
    .{ .label = "単語", .actions = &.{ .@"copy_mode.next_word", .@"copy_mode.previous_word", .@"copy_mode.word_end" } },
    .{ .label = "行頭/文字/行末", .actions = &.{ .@"copy_mode.line_start", .@"copy_mode.first_char", .@"copy_mode.line_end" } },
    .{ .label = "先頭/最後", .actions = &.{ .@"copy_mode.top", .@"copy_mode.bottom" } },
    .{ .label = "半画面", .actions = &.{ .@"copy_mode.half_page_up", .@"copy_mode.half_page_down" } },
    .{ .label = "プロンプト", .actions = &.{ .@"copy_mode.previous_prompt", .@"copy_mode.next_prompt" } },
    .{ .label = "出力を選ぶ", .actions = &.{.@"copy_mode.select_output"} },
    .{ .label = "URL", .actions = &.{.@"copy_mode.open_url"} },
    .{ .label = "反対の端", .actions = &.{.@"copy_mode.other_end"} },
    .{ .label = "選択を外す", .actions = &.{.@"copy_mode.cancel"} },
    .{ .label = "画面の上/中/下", .actions = &.{ .@"copy_mode.screen_top", .@"copy_mode.screen_middle", .@"copy_mode.screen_bottom" } },
    .{ .label = "1画面", .actions = &.{ .@"copy_mode.page_up", .@"copy_mode.page_down" } },
    .{ .label = "1行送る", .actions = &.{ .@"copy_mode.scroll_up", .@"copy_mode.scroll_down" } },
};

pub const max_rows = 3;
/// 項目の間
const gap = 2;

pub const Placed = struct {
    row: usize,
    col: usize,
    label: []const u8,
    label_col: usize,
    buf: [96]u8,
    len: usize,

    pub fn keys(self: *const Placed) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const Layout = struct {
    items: [hints.len]Placed = undefined,
    len: usize = 0,
    /// 割り当てのあるものが、すべて入った
    complete: bool = true,

    /// widths は、行ごとに使えるセルの数
    pub fn init(keymap: *const Keymap, widths: []const usize) Layout {
        var self: Layout = .{};
        var used: [max_rows]usize = @splat(0);
        for (hints) |hint| {
            var item: Placed = .{ .row = 0, .col = 0, .label = hint.label, .label_col = 0, .buf = undefined, .len = 0 };
            item.len = writeKeys(keymap, hint.actions, &item.buf);
            if (item.len == 0) continue; // 割り当てを外してある
            const keys_width = cells(item.keys());
            const width = keys_width + 1 + cells(hint.label);
            // 長いものが入らなくても、短いものは入ることがある
            for (widths, used[0..widths.len], 0..) |limit, *end, row| {
                const col = if (end.* == 0) 0 else end.* + gap;
                if (col + width > limit) continue;
                item.row = row;
                item.col = col;
                item.label_col = col + keys_width + 1;
                end.* = col + width;
                self.items[self.len] = item;
                self.len += 1;
                break;
            } else self.complete = false;
        }
        return self;
    }

    pub fn slice(self: *const Layout) []const Placed {
        return self.items[0..self.len];
    }
};

/// 1文字のキーは `hjkl` のように続け、名前のあるキーは空白で区切る
fn writeKeys(keymap: *const Keymap, actions: []const Action, buf: []u8) usize {
    var w: std.Io.Writer = .fixed(buf);
    var previous_short = true;
    for (actions) |action| {
        const chord = keymap.find(.copy_mode, action) orelse continue;
        const short = chord.key == .char and chord.mods.onlyShiftOrNone();
        if (w.end > 0 and !(short and previous_short)) w.writeByte(' ') catch break;
        const start = w.end;
        w.print("{f}", .{chord}) catch {
            w.end = start;
            break;
        };
        previous_short = short;
    }
    return w.end;
}

fn cells(text: []const u8) usize {
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| n += narrow(c);
    return n;
}

const testing = std.testing;

test "コピーモードの操作を、すべて1回ずつ並べる" {
    for (std.enums.values(Action)) |action| {
        if (action == .@"copy_mode.open" or !std.mem.startsWith(u8, @tagName(action), "copy_mode.")) continue;
        var n: usize = 0;
        for (hints) |hint| n += std.mem.countScalar(Action, hint.actions, action);
        testing.expectEqual(1, n) catch |err| {
            std.debug.print("{t}\n", .{action});
            return err;
        };
    }
}

test Layout {
    var problems: @import("problems.zig").Problems = .init(testing.allocator);
    defer problems.deinit();
    var config = (try @import("config.zig").Config.load(testing.allocator, "[keys.copy_mode]\n\"u\" = \"none\"\n\"h\" = \"none\"\n", &problems)).?;
    defer config.deinit();

    const all: Layout = .init(&config.keymap, &.{1000});
    try testing.expect(all.complete);
    try testing.expectEqual(hints.len - 1, all.len); // URL は外した
    try testing.expectEqualStrings("space", all.items[0].keys());
    try testing.expectEqualStrings("left jkl", all.items[6].keys());

    // 狭ければ省き、行からはみ出さず、重ならない
    for (0..120) |width| {
        const widths = [_]usize{ width / 2, width, width };
        const some: Layout = .init(&config.keymap, &widths);
        var ends: [3]usize = @splat(0);
        for (some.slice()) |item| {
            try testing.expect(item.col >= ends[item.row] and item.label_col > item.col);
            ends[item.row] = item.label_col + cells(item.label);
            try testing.expect(ends[item.row] <= widths[item.row]);
        }
        if (width < 20) try testing.expect(!some.complete);
    }
}
