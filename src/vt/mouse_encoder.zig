//! マウスの操作を、アプリへ送るバイト列に変える。

const std = @import("std");
const core = @import("core.zig");

pub const Button = enum(u8) { left = 0, middle = 1, right = 2, none = 3, wheel_up = 64, wheel_down = 65 };

pub const Event = struct {
    kind: enum { press, release, move },
    button: Button,
    pos: core.Pos,
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
};

pub const max_len = 24;

/// アプリが求めていないものは空
pub fn encode(event: Event, modes: core.Modes, buf: *[max_len]u8) []const u8 {
    const wanted = switch (modes.mouse) {
        .none => false,
        .click => event.kind != .move,
        .drag => event.kind != .move or event.button != .none,
        .motion => true,
    };
    if (!wanted) return "";
    var code: u8 = @backingInt(event.button);
    if (event.kind == .move) code += 32;
    if (event.shift) code += 4;
    if (event.alt) code += 8;
    if (event.ctrl) code += 16;
    const x = @as(u32, event.pos.col) + 1;
    const y = @as(u32, event.pos.row) + 1;
    if (modes.mouse_sgr) {
        return std.fmt.bufPrint(buf, "\x1b[<{d};{d};{d}{c}", .{ code, x, y, @as(u8, if (event.kind == .release) 'm' else 'M') }) catch unreachable;
    }
    // 古い形式は、離したボタンを区別できず、223 より先の位置も表せない
    if (x > 223 or y > 223) return "";
    if (event.kind == .release) code = code & ~@as(u8, 3) | 3;
    return std.fmt.bufPrint(buf, "\x1b[M{c}{c}{c}", .{ code + 32, @as(u8, @intCast(x + 32)), @as(u8, @intCast(y + 32)) }) catch unreachable;
}

test encode {
    const expect = std.testing.expectEqualStrings;
    var buf: [max_len]u8 = undefined;
    const press: Event = .{ .kind = .press, .button = .left, .pos = .{ .row = 2, .col = 4 } };
    var release = press;
    release.kind = .release;
    var drag = press;
    drag.kind = .move;
    var move = drag;
    move.button = .none;
    var wheel = press;
    wheel.button = .wheel_down;
    wheel.ctrl = true;

    try expect("", encode(press, .{}, &buf));
    try expect("\x1b[<0;5;3M", encode(press, .{ .mouse = .click, .mouse_sgr = true }, &buf));
    try expect("\x1b[<0;5;3m", encode(release, .{ .mouse = .click, .mouse_sgr = true }, &buf));
    try expect("", encode(drag, .{ .mouse = .click, .mouse_sgr = true }, &buf));
    try expect("\x1b[<32;5;3M", encode(drag, .{ .mouse = .drag, .mouse_sgr = true }, &buf));
    try expect("", encode(move, .{ .mouse = .drag, .mouse_sgr = true }, &buf));
    try expect("\x1b[<35;5;3M", encode(move, .{ .mouse = .motion, .mouse_sgr = true }, &buf));
    try expect("\x1b[<81;5;3M", encode(wheel, .{ .mouse = .click, .mouse_sgr = true }, &buf));
    try expect("\x1b[M %#", encode(press, .{ .mouse = .click }, &buf));
    try expect("\x1b[M#%#", encode(release, .{ .mouse = .click }, &buf));
    var far = press;
    far.pos.col = 4095;
    try expect("", encode(far, .{ .mouse = .click }, &buf));
    try expect("\x1b[<0;4096;3M", encode(far, .{ .mouse = .click, .mouse_sgr = true }, &buf));
}
