//! ウィンドウから届く「キー」と「文字」の2種類の通知を、1つの Chord の列にまとめる。
//!
//! 印字文字は文字の通知から、修飾付きと制御キーはキーの通知から取る。二重には数えない。

const std = @import("std");
const Allocator = std.mem.Allocator;
const keymap = @import("keymap.zig");
const Chord = keymap.Chord;

pub const Router = struct {
    queue: std.ArrayList(Chord) = .empty,
    last: enum {
        /// 文字の通知を待つ
        text,
        /// Ctrl+Space などをキーとして数えた。同じキーから届く文字を1つ無視する
        taken,
        /// Ctrl+Alt 付き。AltGr かもしれず、文字が続けばそちらに置き換える
        maybe_altgr,
    } = .text,

    pub fn deinit(self: *Router, gpa: Allocator) void {
        self.queue.deinit(gpa);
    }

    /// 押したとき（連打を含む）に呼ぶ。key は Shift なしで打ったときの文字か、名前のあるキー。
    /// 分からなければ null
    pub fn key(self: *Router, gpa: Allocator, pressed: ?keymap.Key, mods: keymap.Mods) void {
        self.last = .text;
        const k = pressed orelse return;
        const typed = switch (k) {
            .char => true,
            .named => |named| named == .space,
        };
        // 普通の文字は、配列と Shift を反映した通知が別に来る
        if (typed and !mods.ctrl and !mods.alt and !mods.super) return;
        self.queue.append(gpa, .{ .mods = mods, .key = k }) catch return;
        // Enter などが生む文字は制御文字だけなので、char が捨てる
        if (typed) self.last = if (mods.ctrl and mods.alt) .maybe_altgr else .taken;
    }

    pub fn char(self: *Router, gpa: Allocator, c: u21) void {
        if (c < 0x20 or c == 0x7F or (c >= 0xD800 and c < 0xE000)) return;
        switch (self.last) {
            .text => {},
            .taken => {
                self.last = .text;
                return;
            },
            .maybe_altgr => _ = self.queue.pop(),
        }
        self.last = .text;
        self.queue.append(gpa, .fromChar(c)) catch {};
    }

    /// 取り出し終えたら呼ぶ
    pub fn clear(self: *Router) void {
        self.queue.clearRetainingCapacity();
        // キーに続く文字は、同じ回のイベント処理で届く。後から来た文字は別の入力
        self.last = .text;
    }
};

const testing = std.testing;

test Router {
    const gpa = testing.allocator;
    var r: Router = .{};
    defer r.deinit(gpa);
    const expect = struct {
        fn f(router: *Router, names: []const []const u8) !void {
            try testing.expectEqual(names.len, router.queue.items.len);
            for (names, router.queue.items) |name, chord| try testing.expectEqual(try Chord.parse(name), chord);
            router.clear();
        }
    }.f;
    // 普通の文字は1回だけ
    r.key(gpa, .{ .char = 'a' }, .{ .shift = true });
    r.char(gpa, 'A');
    r.key(gpa, .{ .named = .space }, .{});
    r.char(gpa, ' ');
    try expect(&r, &.{ "A", "space" });
    // Ctrl+Space の後に届く空白は数えない
    r.key(gpa, .{ .named = .space }, .{ .ctrl = true });
    r.char(gpa, ' ');
    r.key(gpa, .{ .named = .enter }, .{});
    r.char(gpa, '\r');
    r.key(gpa, .{ .char = 'j' }, .{ .ctrl = true });
    r.char(gpa, '\n');
    try expect(&r, &.{ "ctrl+space", "enter", "ctrl+j" });
    // Enter の直後に、文字だけが届いても失わない
    r.key(gpa, .{ .named = .enter }, .{});
    r.char(gpa, '\r');
    r.char(gpa, 'a');
    try expect(&r, &.{ "enter", "a" });
    // AltGr は文字になり、文字が続かなければ Ctrl+Alt のまま
    r.key(gpa, .{ .char = 'q' }, .{ .ctrl = true, .alt = true });
    r.char(gpa, '@');
    r.key(gpa, .{ .char = 'x' }, .{ .ctrl = true, .alt = true });
    try expect(&r, &.{ "@", "ctrl+alt+x" });
    // 外部の入力ツールは、キーなしで文字だけを送ることがある
    r.char(gpa, 'x');
    try expect(&r, &.{"x"});
    // 知らないキーと、キーなしで届く文字
    r.key(gpa, null, .{});
    r.char(gpa, 'é');
    r.char(gpa, 'z');
    try expect(&r, &.{ "é", "z" });
}
