//! コマンドパレットの中身。打った文字で操作を絞り込み、選ばせる。描くことと、実行することは知らない。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("action.zig").Action;
const Composer = @import("composer.zig").Composer;
const Env = @import("../skk/engine.zig").Env;

/// 使った順番。大きいほど新しく、0 は使っていない
pub const Used = std.EnumArray(Action, u32);

const all = blk: {
    var out: []const Action = &.{};
    @setEvalBranchQuota(20_000);
    for (std.enums.values(Action)) |action| if (action.inPalette()) {
        out = out ++ .{action};
    };
    break :blk out;
};

pub const Palette = struct {
    editor: Composer,
    buf: [all.len]Action = undefined,
    count: usize = 0,
    selected: usize = 0,
    /// 選んだ行が見えるところまで送る
    reveal: bool = true,
    /// 選んだ操作に割り当てるキーを待っている
    capturing: bool = false,
    /// 下に出す知らせ。空なら操作の説明を出す
    message: std.ArrayList(u8) = .empty,

    /// `env` は Palette より長く残しておくこと
    pub fn init(gpa: Allocator, env: *const Env, used: *const Used) Palette {
        var self: Palette = .{ .editor = .init(gpa, env) };
        self.editor.line = .{};
        self.filter(used);
        return self;
    }

    pub fn deinit(self: *Palette) void {
        self.message.deinit(self.editor.gpa);
        self.editor.deinit();
        self.* = undefined;
    }

    pub fn say(self: *Palette, comptime fmt: []const u8, args: anytype) void {
        self.message.clearRetainingCapacity();
        self.message.print(self.editor.gpa, fmt, args) catch {};
    }

    pub fn matches(self: *const Palette) []const Action {
        return self.buf[0..self.count];
    }

    /// 選んでいる操作。1つも合わなければ null
    pub fn chosen(self: *const Palette) ?Action {
        return if (self.selected < self.count) self.buf[self.selected] else null;
    }

    pub fn move(self: *Palette, down: bool) void {
        self.selected = if (down) @min(self.selected + 1, self.count -| 1) else self.selected -| 1;
        self.reveal = true;
    }

    /// 打った文字が変わったら呼ぶ。空白で区切った語をすべて含むものを、最近使った順に並べる
    pub fn filter(self: *Palette, used: *const Used) void {
        const text = self.editor.line.?.text.items;
        const before = self.chosen();
        self.count = 0;
        for (all) |action| if (matchesAll(action, text)) {
            self.buf[self.count] = action;
            self.count += 1;
        };
        std.mem.sort(Action, self.buf[0..self.count], used, struct {
            fn lessThan(u: *const Used, a: Action, b: Action) bool {
                return u.get(a) > u.get(b);
            }
        }.lessThan);
        // カーソルを動かしただけなら、選んだ行は変えない
        if (before != null and before == self.chosen()) return;
        self.selected = 0;
        self.reveal = true;
    }
};

fn matchesAll(action: Action, text: []const u8) bool {
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| {
        if (std.ascii.findIgnoreCase(@tagName(action), word) != null) continue;
        if (std.ascii.findIgnoreCase(action.description(), word) == null) return false;
    }
    return true;
}

const testing = std.testing;

test Palette {
    var skk: @import("skk.zig").Skk = undefined;
    try skk.init(testing.allocator, &.{}, null);
    defer skk.deinit();
    var used: Used = .initFill(0);
    used.set(.@"tab.close", 1);
    used.set(.@"tab.rename", 2);
    var p: Palette = .init(testing.allocator, &skk.env, &used);
    defer p.deinit();
    // 最近使ったものが先
    try testing.expectEqual(all.len, p.count);
    try testing.expectEqualSlices(Action, &.{ .@"tab.rename", .@"tab.close", .copy }, p.matches()[0..3]);
    p.move(false);
    try testing.expectEqual(.@"tab.rename", p.chosen().?);
    for (0..all.len + 5) |_| p.move(true);
    try testing.expectEqual(all.len - 1, p.selected);

    const type_text = struct {
        fn f(palette: *Palette, u: *const Used, text: []const u8) void {
            _ = palette.editor.line.?.perform(.@"line_edit.kill_to_start");
            _ = palette.editor.insert(text);
            palette.filter(u);
        }
    }.f;
    type_text(&p, &used, "SPLIT");
    try testing.expectEqualSlices(Action, &.{ .@"pane.split_right", .@"pane.split_down" }, p.matches());
    p.move(true);
    p.filter(&used);
    try testing.expectEqual(.@"pane.split_down", p.chosen().?);
    type_text(&p, &used, "枠 右  新しい");
    try testing.expectEqualSlices(Action, &.{.@"pane.split_right"}, p.matches());
    type_text(&p, &used, "ない操作");
    try testing.expectEqual(null, p.chosen());
    p.move(true);
    try testing.expectEqual(null, p.chosen());
}
