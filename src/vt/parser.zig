//! 端末に届くバイト列を、文字と制御列に分ける。意味は解釈しない（state.zig の仕事）。
//!
//! 入力は信用しない。数と長さには上限があり、どんなバイト列でも落ちない。
//! どこで分割して渡しても、結果は同じになる。
//!
//! 受け手（handler）は次の関数を持つ。スライスは呼び出しの間だけ有効。
//!
//!   print(u21)      制御文字は来ない
//!   control(u8)     C0。NUL、ESC、CAN、SUB、DEL は来ない
//!   escape(Escape)
//!   csi(Csi)
//!   osc([]const u8) 中身は UTF-8 とは限らない。C0 と DEL は除いてある
//!   oscTooLong([]const u8) 長すぎて捨てた OSC の、先頭の部分
//!   dcs(Csi, []const u8)

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_params = 32;
pub const max_intermediates = 2;
const replacement = 0xFFFD;

pub const Param = struct {
    /// 省略されていれば null。大きすぎる数は 65535 になる
    value: ?u16 = null,
    /// 前の引数と `:` でつながっている
    sub: bool = false,
};

pub const Escape = struct {
    intermediates: []const u8,
    final: u8,
};

pub const Csi = struct {
    /// `<` `=` `>` `?`。なければ 0
    marker: u8,
    /// max_params を超えた分は捨ててある
    params: []const Param,
    intermediates: []const u8,
    final: u8,

    /// 省略されていれば default
    pub fn arg(self: Csi, index: usize, default: u16) u16 {
        if (index >= self.params.len) return default;
        return self.params[index].value orelse default;
    }

    /// 移動量や個数。省略と 0 は 1 とみなす
    pub fn count(self: Csi, index: usize) u16 {
        return @max(1, self.arg(index, 1));
    }
};

const State = enum {
    ground,
    escape,
    escape_intermediate,
    param,
    intermediate,
    /// 形が不正な CSI。終わりまで読み捨てる
    ignore,
    osc,
    dcs,
    /// SOS、PM、APC と、形が不正な DCS。終わりまで読み捨てる
    skip_string,
};

pub const Parser = struct {
    gpa: Allocator,
    /// OSC と DCS の中身の上限。超えたら、その文字列を丸ごと捨てる
    max_string: usize = 1024 * 1024,

    state: State = .ground,
    /// 文字列の中で ESC を受け取り、次のバイトを待っている
    string_esc: bool = false,
    /// 引数を読んでいるのが CSI ではなく DCS
    is_dcs: bool = false,

    utf8: Utf8 = .{},

    marker: u8 = 0,
    params: [max_params]Param = undefined,
    /// 読んだ引数の数。max_params で止まる
    param_len: usize = 0,
    /// 上限を超えた引数を読んでいる
    param_overflow: bool = false,
    intermediates: [max_intermediates]u8 = undefined,
    intermediate_len: usize = 0,
    /// DCS の終端の文字
    final: u8 = 0,

    string: std.ArrayList(u8) = .empty,
    string_overflow: bool = false,

    pub fn init(gpa: Allocator) Parser {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Parser) void {
        self.string.deinit(self.gpa);
        self.* = undefined;
    }

    pub fn feed(self: *Parser, bytes: []const u8, handler: anytype) void {
        for (bytes) |byte| self.feedByte(byte, handler);
    }

    fn feedByte(self: *Parser, byte: u8, handler: anytype) void {
        switch (self.state) {
            .osc, .dcs, .skip_string => return self.stringByte(byte, handler),
            else => {},
        }
        if (self.state == .ground and self.groundText(byte, handler)) return;

        switch (byte) {
            0x18, 0x1A => self.state = .ground, // CAN、SUB は途中の制御列を取り消す
            0x1B => self.enterEscape(),
            0x00, 0x7F => {},
            0x01...0x17, 0x19, 0x1C...0x1F => handler.control(byte),
            0x20...0x7E => self.sequenceByte(byte, handler),
            0x80...0xFF => {
                // 制御列は ASCII だけでできている。壊れた列をやめ、文字として読み直す
                self.state = .ground;
                _ = self.groundText(byte, handler);
            },
        }
    }

    /// 文字として処理したら true
    fn groundText(self: *Parser, byte: u8, handler: anytype) bool {
        if (byte < 0x80 and self.utf8.need == 0) {
            if (byte < 0x20 or byte == 0x7F) return false;
            handler.print(byte);
            return true;
        }
        switch (self.utf8.next(byte)) {
            .pending => return true,
            .char => |c| {
                // C1 制御文字。UTF-8 の端末では使われないので捨てる
                if (c >= 0xA0) handler.print(c);
                return true;
            },
            .invalid => {
                handler.print(replacement);
                return true;
            },
            .invalid_retry => {
                handler.print(replacement);
                return self.groundText(byte, handler); // 状態は戻してあるので、再帰は1回で終わる
            },
        }
    }

    fn enterEscape(self: *Parser) void {
        self.state = .escape;
        self.intermediate_len = 0;
    }

    fn enterParams(self: *Parser, is_dcs: bool) void {
        self.state = .param;
        self.is_dcs = is_dcs;
        self.marker = 0;
        self.param_len = 0;
        self.param_overflow = false;
        self.intermediate_len = 0;
    }

    fn enterString(self: *Parser, state: State) void {
        self.state = state;
        self.string_esc = false;
        self.string_overflow = false;
        // 一度大きな文字列が来ても、そのメモリを持ち続けない
        if (self.string.capacity > 64 * 1024) {
            self.string.clearAndFree(self.gpa);
        } else {
            self.string.clearRetainingCapacity();
        }
    }

    /// 0x20 から 0x7E まで
    fn sequenceByte(self: *Parser, byte: u8, handler: anytype) void {
        switch (self.state) {
            .escape => switch (byte) {
                '[' => self.enterParams(false),
                'P' => self.enterParams(true),
                ']' => self.enterString(.osc),
                'X', '^', '_' => self.enterString(.skip_string),
                else => self.escapeByte(byte, handler),
            },
            .escape_intermediate => self.escapeByte(byte, handler),
            .param => switch (byte) {
                '0'...'9' => self.digit(byte - '0'),
                ';', ':' => self.separator(byte == ':'),
                '<'...'?' => {
                    // 先頭にだけ置ける
                    if (self.marker == 0 and self.param_len == 0) {
                        self.marker = byte;
                    } else self.reject();
                },
                0x20...0x2F => {
                    self.state = .intermediate;
                    self.intermediate(byte);
                },
                else => self.finishSequence(byte, handler),
            },
            .intermediate => switch (byte) {
                0x20...0x2F => self.intermediate(byte),
                0x30...0x3F => self.reject(),
                else => self.finishSequence(byte, handler),
            },
            .ignore => if (byte >= 0x40) {
                self.state = .ground;
            },
            .ground, .osc, .dcs, .skip_string => unreachable, // feedByte が先に処理する
        }
    }

    fn escapeByte(self: *Parser, byte: u8, handler: anytype) void {
        if (byte < 0x30) {
            self.state = .escape_intermediate;
            // 溢れた列は、数だけ数えて最後に捨てる
            if (self.intermediate_len < max_intermediates) self.intermediates[self.intermediate_len] = byte;
            self.intermediate_len = @min(self.intermediate_len + 1, max_intermediates + 1);
            return;
        }
        self.state = .ground;
        if (self.intermediate_len > max_intermediates) return;
        handler.escape(Escape{
            .intermediates = self.intermediates[0..self.intermediate_len],
            .final = byte,
        });
    }

    fn intermediate(self: *Parser, byte: u8) void {
        if (self.intermediate_len == max_intermediates) return self.reject();
        self.intermediates[self.intermediate_len] = byte;
        self.intermediate_len += 1;
    }

    fn digit(self: *Parser, d: u8) void {
        if (self.param_overflow) return;
        if (self.param_len == 0) self.pushParam(false);
        const p = &self.params[self.param_len - 1];
        p.value = (p.value orelse 0) *| 10 +| d;
    }

    fn separator(self: *Parser, sub: bool) void {
        // `;5` は、省略された1つ目と 5
        if (self.param_len == 0) self.pushParam(false);
        self.pushParam(sub);
    }

    fn pushParam(self: *Parser, sub: bool) void {
        if (self.param_len == max_params) {
            self.param_overflow = true;
            return;
        }
        self.params[self.param_len] = .{ .sub = sub };
        self.param_len += 1;
    }

    fn reject(self: *Parser) void {
        if (self.is_dcs) self.enterString(.skip_string) else self.state = .ignore;
    }

    fn header(self: *const Parser, final: u8) Csi {
        return .{
            .marker = self.marker,
            .params = self.params[0..self.param_len],
            .intermediates = self.intermediates[0..self.intermediate_len],
            .final = final,
        };
    }

    fn finishSequence(self: *Parser, final: u8, handler: anytype) void {
        if (self.is_dcs) {
            self.final = final;
            return self.enterString(.dcs);
        }
        self.state = .ground;
        handler.csi(self.header(final));
    }

    fn stringByte(self: *Parser, byte: u8, handler: anytype) void {
        if (byte == 0x00 or byte == 0x7F) return;
        if (self.string_esc) {
            self.string_esc = false;
            if (byte == '\\') return self.finishString(handler);
            // 終わっていない文字列は捨て、ESC から読み直す
            self.enterEscape();
            return self.feedByte(byte, handler);
        }
        switch (byte) {
            0x18, 0x1A => self.state = .ground,
            0x1B => self.string_esc = true,
            0x07 => if (self.state == .osc) self.finishString(handler),
            0x00...0x06, 0x08...0x17, 0x19, 0x1C...0x1F => {},
            // 0x9C は終端とみなさない。「本」などの UTF-8 に含まれる
            else => self.appendString(byte),
        }
    }

    fn appendString(self: *Parser, byte: u8) void {
        if (self.state == .skip_string or self.string_overflow) return;
        if (self.string.items.len < self.max_string) {
            if (self.string.append(self.gpa, byte)) |_| return else |_| {}
        }
        self.string_overflow = true;
    }

    fn finishString(self: *Parser, handler: anytype) void {
        const state = self.state;
        self.state = .ground;
        if (self.string_overflow) {
            if (state == .osc) handler.oscTooLong(@as([]const u8, self.string.items));
            return;
        }
        switch (state) {
            .osc => handler.osc(@as([]const u8, self.string.items)),
            .dcs => handler.dcs(self.header(self.final), @as([]const u8, self.string.items)),
            else => {},
        }
    }
};

/// 1バイトずつ読む UTF-8。不正な列の置き換え方は WHATWG の規則と同じ
const Utf8 = struct {
    /// 残りのバイト数
    need: u2 = 0,
    code: u21 = 0,
    /// 次のバイトの範囲。長すぎる表現、サロゲート、U+10FFFF より上を弾く
    lower: u8 = 0x80,
    upper: u8 = 0xBF,

    const Result = union(enum) {
        pending,
        char: u21,
        invalid,
        /// 直前までの列が不正。このバイトは読み直す
        invalid_retry,
    };

    fn next(self: *Utf8, byte: u8) Result {
        if (self.need == 0) {
            switch (byte) {
                0x00...0x7F => return .{ .char = byte },
                0xC2...0xDF => self.start(1, byte & 0x1F),
                0xE0...0xEF => {
                    self.start(2, byte & 0x0F);
                    if (byte == 0xE0) self.lower = 0xA0;
                    if (byte == 0xED) self.upper = 0x9F;
                },
                0xF0...0xF4 => {
                    self.start(3, byte & 0x07);
                    if (byte == 0xF0) self.lower = 0x90;
                    if (byte == 0xF4) self.upper = 0x8F;
                },
                else => return .invalid,
            }
            return .pending;
        }
        if (byte < self.lower or byte > self.upper) {
            self.* = .{};
            return .invalid_retry;
        }
        self.lower = 0x80;
        self.upper = 0xBF;
        self.code = self.code << 6 | (byte & 0x3F);
        self.need -= 1;
        return if (self.need == 0) .{ .char = self.code } else .pending;
    }

    fn start(self: *Utf8, need: u2, bits: u8) void {
        self.* = .{ .need = need, .code = bits };
    }
};

// ---- テスト ----

const testing = std.testing;

/// 受け取ったものを文字列に書き出す
const Recorder = struct {
    out: std.ArrayList(u8) = .empty,
    in_text: bool = false,

    fn deinit(self: *Recorder) void {
        self.out.deinit(testing.allocator);
    }

    fn write(self: *Recorder, comptime fmt: []const u8, args: anytype) void {
        self.out.print(testing.allocator, fmt, args) catch @panic("メモリ不足");
    }

    fn begin(self: *Recorder) void {
        self.in_text = false;
        if (self.out.items.len > 0) self.write(" ", .{});
    }

    pub fn print(self: *Recorder, c: u21) void {
        std.debug.assert(c >= 0x20 and !(c >= 0x7F and c < 0xA0));
        if (!self.in_text) self.begin();
        self.in_text = true;
        self.write("{u}", .{c});
    }

    pub fn control(self: *Recorder, c: u8) void {
        self.begin();
        self.write("<{X:0>2}>", .{c});
    }

    pub fn escape(self: *Recorder, e: Escape) void {
        self.begin();
        self.write("ESC({s}{c})", .{ e.intermediates, e.final });
    }

    fn sequence(self: *Recorder, s: Csi) void {
        std.debug.assert(s.params.len <= max_params and s.intermediates.len <= max_intermediates);
        if (s.marker != 0) self.write("{c}", .{s.marker});
        for (s.params, 0..) |p, i| {
            if (i > 0) self.write("{c}", .{@as(u8, if (p.sub) ':' else ';')});
            if (p.value) |v| self.write("{d}", .{v}) else self.write("_", .{});
        }
        self.write("{s}{c}", .{ s.intermediates, s.final });
    }

    pub fn csi(self: *Recorder, s: Csi) void {
        self.begin();
        self.write("CSI(", .{});
        self.sequence(s);
        self.write(")", .{});
    }

    pub fn osc(self: *Recorder, data: []const u8) void {
        self.begin();
        self.write("OSC({s})", .{data});
    }

    pub fn oscTooLong(_: *Recorder, _: []const u8) void {}

    pub fn dcs(self: *Recorder, s: Csi, data: []const u8) void {
        self.begin();
        self.write("DCS(", .{});
        self.sequence(s);
        self.write("|{s})", .{data});
    }
};

/// 途中で分けて渡し、結果を返す。max_string は小さくして、上限も通るようにする
fn record(input: []const u8, split: usize, max_string: usize) !Recorder {
    var parser: Parser = .init(testing.allocator);
    defer parser.deinit();
    parser.max_string = max_string;
    var recorder: Recorder = .{};
    parser.feed(input[0..split], &recorder);
    parser.feed(input[split..], &recorder);
    return recorder;
}

fn expect(expected: []const u8, input: []const u8) !void {
    for (0..input.len + 1) |split| {
        var r = try record(input, split, 1024);
        defer r.deinit();
        try testing.expectEqualStrings(expected, r.out.items);
    }
}

test "文字と C0" {
    try expect("ab漢字🎉 <0D> <0A> c", "ab漢字🎉\r\nc");
    try expect("ab", "a\x00\x7fb");
}

test "不正な UTF-8 は U+FFFD にし、続きの文字を失わない" {
    try expect("\u{FFFD}a", "\xe3a");
    try expect("\u{FFFD}a", "\xe6\xbca");
    try expect("\u{FFFD} <0A>", "\xe6\xbc\n");
    try expect("\u{FFFD} CSI(m)", "\xe6\x1b[m");
    try expect("\u{FFFD}漢", "\xe6\xbc\xe6\xbc\xa2");
    try expect("\u{FFFD}\u{FFFD}", "\xc0\x80"); // 長すぎる表現
    try expect("\u{FFFD}\u{FFFD}\u{FFFD}", "\xed\xa0\x80"); // サロゲート
    try expect("\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}", "\xf4\x90\x80\x80"); // U+10FFFF より上
    try expect("\u{FFFD}\u{FFFD}", "\xff\x9b");
}

test "C1 制御文字は、UTF-8 で書かれていても働かない" {
    try expect("31mx", "\u{9b}31mx");
    try expect("ab", "a\u{80}b");
}

test "CSI" {
    try expect("CSI(m)", "\x1b[m");
    try expect("CSI(1;31m)", "\x1b[1;31m");
    try expect("CSI(_;5H)", "\x1b[;5H");
    try expect("CSI(5;_H)", "\x1b[5;H");
    try expect("CSI(?1049;2004h)", "\x1b[?1049;2004h");
    try expect("CSI(38:2:_:1:2:3;1m)", "\x1b[38:2::1:2:3;1m");
    try expect("CSI(2 q) CSI(?1$p)", "\x1b[2 q\x1b[?1$p");
    try expect("CSI(65535A)", "\x1b[99999999999999999999A");
}

test "CSI の途中の制御文字" {
    try expect("<0A> CSI(12A)", "\x1b[1\n2A"); // C0 はすぐに働く
    try expect("2A", "\x1b[1\x182A"); // CAN は取り消す
    try expect("CSI(3B)", "\x1b[1\x1b[3B"); // ESC は始めからやり直す
    try expect("漢m", "\x1b[1漢m");
}

test "形が不正な CSI は終わりまで捨てる" {
    try expect("x", "\x1b[1?2hx");
    try expect("x", "\x1b[??1hx");
    try expect("x", "\x1b[1 2qx");
    try expect("x", "\x1b[1 !\"qx");
}

test "Csi.arg と count" {
    const s: Csi = .{ .marker = 0, .params = &.{ .{}, .{ .value = 0 }, .{ .value = 7 } }, .intermediates = "", .final = 'A' };
    try testing.expectEqual(9, s.arg(0, 9));
    try testing.expectEqual(0, s.arg(1, 9));
    try testing.expectEqual(9, s.arg(3, 9));
    try testing.expectEqual(1, s.count(0));
    try testing.expectEqual(1, s.count(1));
    try testing.expectEqual(7, s.count(2));
    try testing.expectEqual(1, s.count(3));
}

test "ESC" {
    try expect("ESC(7) ESC((0) ESC(#8) ESC(c)", "\x1b7\x1b(0\x1b#8\x1bc");
    try expect("ESC(\\)", "\x1b\\"); // 単独の ST
    try expect("x", "\x1b !\"Fx"); // 中間文字が多すぎる
    try expect("ESC(7)", "\x1b\x1b7");
}

test "OSC" {
    try expect("OSC(2;題名)", "\x1b]2;題名\x07");
    try expect("OSC(2;日本) x", "\x1b]2;日本\x1b\\x"); // 本 は 0x9C を含む
    try expect("OSC(2;ab)", "\x1b]2;a\nb\x07");
    try expect("OSC()", "\x1b]\x07");
    try expect("x", "\x1b]2;a\x18x");
    try expect("CSI(1m)", "\x1b]2;a\x1b[1m"); // 終端のない OSC は捨てる
}

test "DCS" {
    try expect("DCS($q|m)", "\x1bP$qm\x1b\\");
    try expect("DCS(>1;2q|a) x", "\x1bP>1;2qa\x07\x1b\\x"); // BEL では終わらない
    try expect("x", "\x1bP1?2qabc\x1b\\x");
}

test "SOS、PM、APC は読み捨てる" {
    try expect("abcd", "a\x1bXzz\x07z\x1b\\b\x1b^zz\x1b\\c\x1b_zz\x1b\\d");
}

test "長すぎる文字列は丸ごと捨てる" {
    var r = try record("\x1b]12345678\x07\x1b]123456789\x07\x1b]1\x07", 0, 8);
    defer r.deinit();
    try testing.expectEqualStrings("OSC(12345678) OSC(1)", r.out.items);
}

test "メモリが足りなければ、その文字列だけを捨てる" {
    var parser: Parser = .init(testing.failing_allocator);
    defer parser.deinit();
    var r: Recorder = .{};
    defer r.deinit();
    parser.feed("\x1b]2;a\x07b", &r);
    try testing.expectEqualStrings("b", r.out.items);
}

// third_party/AUDIT.md の libvterm の欠陥。番号は表のもの

test "監査1: 引数が多すぎる CSI" {
    const kept = comptime repeat("1;", max_params - 1) ++ "1";
    try expect("CSI(" ++ kept ++ "m) x", "\x1b[" ++ comptime repeat("1;", 40) ++ "9mx");
    try expect("CSI(" ++ kept ++ "m)", "\x1b[" ++ kept ++ "m");
}

fn repeat(comptime s: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ s;
    return out;
}

test "監査4: 長い文字列の後の、途中で切れた UTF-8" {
    const input: [1023]u8 = @splat('a');
    var r = try record(&(input ++ "\xe3a".*), 1024, 8);
    defer r.deinit();
    try testing.expectEqualStrings(&(input ++ "\u{FFFD}a".*), r.out.items);
}

test "監査7: ESC NUL で切れた OSC" {
    try expect("", "\x1b]2;a\x1b\x00");
    try expect("OSC(2;a)", "\x1b]2;a\x1b\x00\\");
}

/// どこで分けても同じ結果になり、落ちないこと
fn checkSplits(input: []const u8) !void {
    var whole = try record(input, 0, 16);
    defer whole.deinit();
    for (1..input.len + 1) |split| {
        var r = try record(input, split, 16);
        defer r.deinit();
        try testing.expectEqualStrings(whole.out.items, r.out.items);
    }
}

test "でたらめな入力" {
    // 制御列になりやすいバイトを多めに混ぜる
    const seeds = "\x1b\x1b\x1b[[]P_X^\\\x07\x18\x00\n;;::0199?>$ !qmh\x9b\x9c\xe6\xbc\xa2\xf0\xed";
    var prng: std.Random.DefaultPrng = .init(0x6f726574);
    const random = prng.random();
    for (0..2000) |_| {
        var buf: [48]u8 = undefined;
        const input = buf[0..random.uintLessThan(usize, buf.len + 1)];
        for (input) |*b| b.* = if (random.uintLessThan(u8, 8) == 0)
            random.int(u8)
        else
            seeds[random.uintLessThan(usize, seeds.len)];
        try checkSplits(input);
    }
}

fn fuzzOne(_: void, smith: *testing.Smith) !void {
    var buf: [256]u8 = undefined;
    const len = smith.slice(&buf);
    try checkSplits(buf[0..len]);
}

test "ファズ" {
    try testing.fuzz({}, fuzzOne, .{});
}
