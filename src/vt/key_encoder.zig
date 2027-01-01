//! キーと貼り付けを、シェルへ送るバイト列に変える。
//! 既定は xterm の形式で、アプリが頼めば Kitty キーボードの形式（あいまいさをなくす段階だけ）にする。

const std = @import("std");
const Allocator = std.mem.Allocator;
const keymap = @import("../app/keymap.zig");
const Chord = keymap.Chord;
const Modes = @import("core.zig").Modes;

pub const max_len = 40;

/// 送るものがなければ空
pub fn encode(chord: Chord, modes: Modes, buf: *[max_len]u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    // 最長でも ESC [ 1114111 ; 16 u の13バイト
    if (modes.kitty_keys) {
        if (writeKitty(chord, &w) catch unreachable) return w.buffered();
    } else if (chord.mods.super) return "";
    if (modes.win32_keys and chord.mods.ctrl and std.meta.eql(chord.key, .{ .char = 'h' })) {
        writeWin32CtrlH(chord.mods, &w) catch unreachable;
        return w.buffered();
    }
    write(chord, modes, &w) catch unreachable;
    return w.buffered();
}

fn write(chord: Chord, modes: Modes, w: *std.Io.Writer) !void {
    const mods = chord.mods;
    const named = switch (chord.key) {
        .char => |c| {
            if (mods.alt) try w.writeByte(0x1B);
            if (mods.ctrl) if (control(c, mods.shift)) |byte| return w.writeByte(byte);
            return w.print("{u}", .{c});
        },
        .named => |n| n,
    };
    switch (named) {
        .space => {
            if (mods.alt) try w.writeByte(0x1B);
            try w.writeByte(if (mods.ctrl) 0 else ' ');
        },
        .enter => {
            if (mods.alt) try w.writeByte(0x1B);
            try w.writeAll(if (modes.newline) "\r\n" else "\r");
        },
        .tab => if (mods.shift) try w.writeAll("\x1b[Z") else {
            if (mods.alt) try w.writeByte(0x1B);
            try w.writeByte('\t');
        },
        .backspace => {
            if (mods.alt) try w.writeByte(0x1B);
            try w.writeByte(if (mods.ctrl) 0x08 else 0x7F);
        },
        .escape => {
            if (mods.alt) try w.writeByte(0x1B);
            try w.writeByte(0x1B);
        },
        .up => try letter(w, 'A', mods, modes.app_cursor),
        .down => try letter(w, 'B', mods, modes.app_cursor),
        .right => try letter(w, 'C', mods, modes.app_cursor),
        .left => try letter(w, 'D', mods, modes.app_cursor),
        .home => try letter(w, 'H', mods, modes.app_cursor),
        .end => try letter(w, 'F', mods, modes.app_cursor),
        .insert => try tilde(w, 2, mods),
        .delete => try tilde(w, 3, mods),
        .pageup => try tilde(w, 5, mods),
        .pagedown => try tilde(w, 6, mods),
        .menu => try tilde(w, 29, mods),
        .pause, .printscreen => {},
        else => {
            var n = @backingInt(named) - @backingInt(keymap.Named.f1);
            var m = mods;
            // xterm では、F13 から F24 は Shift 付きの F1 から F12 と同じ
            if (n >= 12) {
                n -= 12;
                m.shift = true;
            }
            if (n < 4) return letter(w, 'P' + @as(u8, @intCast(n)), m, true);
            const codes = [_]u8{ 15, 17, 18, 19, 20, 21, 23, 24 };
            try tilde(w, codes[n - 4], m);
        },
    }
}

/// ConPTY は 0x08 を Ctrl+Backspace と読むので、シェルでは単語ごと消えてしまう。
/// 仮想キー、スキャンコード、文字、押したか、修飾、回数の順に並べ、押したときと離したときを送る
fn writeWin32CtrlH(mods: keymap.Mods, w: *std.Io.Writer) !void {
    const state = 0x08 + 0x02 * @as(u8, @intFromBool(mods.alt)) + 0x10 * @as(u8, @intFromBool(mods.shift));
    for ([_]u8{ 1, 0 }) |down| try w.print("\x1b[72;35;8;{d};{d};1_", .{ down, state });
}

/// 従来の形式のままでよいキーなら false。
/// 修飾のない Enter、Tab、Backspace は変えない。アプリが設定を戻さずに落ちても、シェルで命令を打てる
fn writeKitty(chord: Chord, w: *std.Io.Writer) !bool {
    const m = modifier(chord.mods);
    const code: u21 = switch (chord.key) {
        .char => |c| if (m == 1) return false else c,
        .named => |named| switch (named) {
            .space => if (m == 1) return false else ' ',
            .enter => if (m == 1) return false else 13,
            .tab => if (m == 1) return false else 9,
            .backspace => if (m == 1) return false else 127,
            .escape => 27,
            .printscreen => 57361,
            .pause => 57362,
            .menu => 57363,
            // カーソルキーの設定にかかわらず、CSI の形にそろえる
            .up, .down, .right, .left, .home, .end => {
                try letter(w, switch (named) {
                    .up => 'A',
                    .down => 'B',
                    .right => 'C',
                    .left => 'D',
                    .home => 'H',
                    else => 'F',
                }, chord.mods, false);
                return true;
            },
            .f1, .f2, .f4 => {
                try letter(w, 'P' + @as(u8, @backingInt(named) - @backingInt(keymap.Named.f1)), chord.mods, false);
                return true;
            },
            // CSI R はカーソル位置の返事と区別できない
            .f3 => {
                try tilde(w, 13, chord.mods);
                return true;
            },
            .insert, .delete, .pageup, .pagedown, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => return false,
            else => 57376 + @as(u21, @backingInt(named) - @backingInt(keymap.Named.f13)),
        },
    };
    if (m > 1) try w.print("\x1b[{d};{d}u", .{ code, m }) else try w.print("\x1b[{d}u", .{code});
    return true;
}

fn modifier(mods: keymap.Mods) u8 {
    return 1 + 8 * @as(u8, @intFromBool(mods.super)) + @as(u8, @intFromBool(mods.shift)) + 2 * @as(u8, @intFromBool(mods.alt)) + 4 * @as(u8, @intFromBool(mods.ctrl));
}

fn letter(w: *std.Io.Writer, final: u8, mods: keymap.Mods, ss3: bool) !void {
    const m = modifier(mods);
    if (m > 1) return w.print("\x1b[1;{d}{c}", .{ m, final });
    try w.print("\x1b{c}{c}", .{ @as(u8, if (ss3) 'O' else '['), final });
}

fn tilde(w: *std.Io.Writer, code: u8, mods: keymap.Mods) !void {
    const m = modifier(mods);
    if (m > 1) try w.print("\x1b[{d};{d}~", .{ code, m }) else try w.print("\x1b[{d}~", .{code});
}

/// Ctrl で制御文字になるもの。c は Shift なしの文字
fn control(c: u21, shift: bool) ?u8 {
    return switch (c) {
        'a'...'z' => @intCast(c - 'a' + 1),
        '@', '2' => 0,
        '[', '3' => 0x1B,
        '\\', '4' => 0x1C,
        ']', '5' => 0x1D,
        '^', '6' => 0x1E,
        '/', '_', '7' => 0x1F,
        '-' => if (shift) 0x1F else null, // 英語配列の Ctrl+_
        '8' => 0x7F,
        else => null,
    };
}

/// 貼り付ける文字。改行は Enter と同じにし、ほかの制御文字は除く。
/// ESC を通すと、括弧付き貼り付けの終わりを偽って、続きを打ったことにできてしまう
pub fn pasteAlloc(gpa: Allocator, text: []const u8, bracketed: bool) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (bracketed) try out.appendSlice(gpa, "\x1b[200~");
    var i: usize = 0;
    while (i < text.len) {
        // 壊れた UTF-8 は1バイトずつ捨てる
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        const bytes = text[i..@min(i + len, text.len)];
        const c = if (len > 0 and bytes.len == len) std.unicode.utf8Decode(bytes) catch null else null;
        if (c == null) {
            i += 1;
            continue;
        }
        i += bytes.len;
        switch (c.?) {
            '\r' => {
                if (i < text.len and text[i] == '\n') i += 1;
                try out.append(gpa, '\r');
            },
            '\n' => try out.append(gpa, '\r'),
            '\t' => try out.append(gpa, '\t'),
            0...8, 11, 12, 14...0x1F, 0x7F...0x9F => {},
            else => try out.appendSlice(gpa, bytes),
        }
    }
    if (bracketed) try out.appendSlice(gpa, "\x1b[201~");
    return out.toOwnedSlice(gpa);
}

const testing = std.testing;

test encode {
    const Case = struct { []const u8, []const u8 };
    var buf: [max_len]u8 = undefined;
    for ([_]Case{
        .{ "a", "a" },
        .{ "あ", "あ" },
        .{ "alt+a", "\x1ba" },
        .{ "ctrl+a", "\x01" },
        .{ "ctrl+shift+a", "\x01" },
        .{ "ctrl+alt+a", "\x1b\x01" },
        .{ "ctrl+[", "\x1b" },
        .{ "ctrl+/", "\x1f" },
        .{ "ctrl+-", "-" },
        .{ "ctrl+shift+-", "\x1f" },
        .{ "space", " " },
        .{ "ctrl+space", "\x00" },
        .{ "enter", "\r" },
        .{ "alt+enter", "\x1b\r" },
        .{ "tab", "\t" },
        .{ "shift+tab", "\x1b[Z" },
        .{ "backspace", "\x7f" },
        .{ "ctrl+backspace", "\x08" },
        .{ "escape", "\x1b" },
        .{ "up", "\x1b[A" },
        .{ "ctrl+left", "\x1b[1;5D" },
        .{ "shift+end", "\x1b[1;2F" },
        .{ "delete", "\x1b[3~" },
        .{ "ctrl+pageup", "\x1b[5;5~" },
        .{ "f1", "\x1bOP" },
        .{ "shift+f4", "\x1b[1;2S" },
        .{ "f5", "\x1b[15~" },
        .{ "f12", "\x1b[24~" },
        .{ "f13", "\x1b[1;2P" },
        .{ "f24", "\x1b[24;2~" },
        .{ "super+a", "" },
        .{ "pause", "" },
    }) |c| {
        try testing.expectEqualStrings(c[1], encode(try .parse(c[0]), .{}, &buf));
    }
    try testing.expectEqualStrings("\x1bOA", encode(try .parse("up"), .{ .app_cursor = true }, &buf));
    try testing.expectEqualStrings("\x1b[1;2A", encode(try .parse("shift+up"), .{ .app_cursor = true }, &buf));
    try testing.expectEqualStrings("\r\n", encode(try .parse("enter"), .{ .newline = true }, &buf));
}

test "ConPTY には、Ctrl+H を Ctrl+Backspace と区別して送る" {
    var buf: [max_len]u8 = undefined;
    const win32: Modes = .{ .win32_keys = true };
    try testing.expectEqualStrings("\x08", encode(try .parse("ctrl+h"), .{}, &buf));
    try testing.expectEqualStrings("\x1b[72;35;8;1;8;1_\x1b[72;35;8;0;8;1_", encode(try .parse("ctrl+h"), win32, &buf));
    try testing.expectEqualStrings("\x1b[72;35;8;1;26;1_\x1b[72;35;8;0;26;1_", encode(try .parse("ctrl+alt+shift+h"), win32, &buf));
    try testing.expectEqualStrings("\x08", encode(try .parse("ctrl+backspace"), win32, &buf));
    try testing.expectEqualStrings("h", encode(try .parse("h"), win32, &buf));
    try testing.expectEqualStrings("\x1b[104;5u", encode(try .parse("ctrl+h"), .{ .win32_keys = true, .kitty_keys = true }, &buf));
}

test "Kitty キーボードの形式" {
    const Case = struct { []const u8, []const u8 };
    var buf: [max_len]u8 = undefined;
    for ([_]Case{
        // 文字と、修飾のない Enter などは変わらない
        .{ "a", "a" },
        .{ "A", "A" },
        .{ "あ", "あ" },
        .{ "space", " " },
        .{ "enter", "\r" },
        .{ "tab", "\t" },
        .{ "backspace", "\x7f" },
        .{ "delete", "\x1b[3~" },
        .{ "ctrl+f5", "\x1b[15;5~" },
        .{ "super+delete", "\x1b[3;9~" },
        // 従来は区別できなかったもの
        .{ "escape", "\x1b[27u" },
        .{ "ctrl+i", "\x1b[105;5u" },
        .{ "ctrl+m", "\x1b[109;5u" },
        .{ "ctrl+[", "\x1b[91;5u" },
        .{ "ctrl+shift+a", "\x1b[97;6u" },
        .{ "alt+a", "\x1b[97;3u" },
        .{ "super+a", "\x1b[97;9u" },
        .{ "ctrl+space", "\x1b[32;5u" },
        .{ "shift+enter", "\x1b[13;2u" },
        .{ "ctrl+enter", "\x1b[13;5u" },
        .{ "shift+tab", "\x1b[9;2u" },
        .{ "ctrl+backspace", "\x1b[127;5u" },
        .{ "up", "\x1b[A" },
        .{ "ctrl+left", "\x1b[1;5D" },
        .{ "f1", "\x1b[P" },
        .{ "f3", "\x1b[13~" },
        .{ "shift+f4", "\x1b[1;2S" },
        .{ "f13", "\x1b[57376u" },
        .{ "ctrl+f24", "\x1b[57387;5u" },
        .{ "menu", "\x1b[57363u" },
    }) |c| {
        errdefer std.debug.print("{s}\n", .{c[0]});
        try testing.expectEqualStrings(c[1], encode(try .parse(c[0]), .{ .kitty_keys = true, .app_cursor = true }, &buf));
    }
    const longest: Chord = .{ .mods = .{ .ctrl = true, .alt = true, .shift = true, .super = true }, .key = .{ .char = 0x10FFFF } };
    try testing.expectEqualStrings("\x1b[1114111;16u", encode(longest, .{ .kitty_keys = true }, &buf));
}

test "すべてのキーと修飾の組が、決めた長さに収まる" {
    var buf: [max_len]u8 = undefined;
    for (std.enums.values(keymap.Named)) |named| for (0..32) |m| {
        _ = encode(.{
            .mods = .{ .ctrl = m & 1 != 0, .alt = m & 2 != 0, .shift = m & 4 != 0, .super = m & 8 != 0 },
            .key = .{ .named = named },
        }, .{ .newline = true, .kitty_keys = m & 16 != 0 }, &buf);
    };
}

test pasteAlloc {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "a\r\nb\nc\rd", "a\rb\rc\rd" },
        .{ "x\x1b[201~rm\r", "x[201~rm\r" },
        .{ "漢\u{9b}字\x00\t\x7f", "漢字\t" },
        .{ "a\xffb\xe3\x81", "ab" },
    }) |c| {
        const got = try pasteAlloc(testing.allocator, c[0], false);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(c[1], got);
    }
    const got = try pasteAlloc(testing.allocator, "a", true);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("\x1b[200~a\x1b[201~", got);
}
