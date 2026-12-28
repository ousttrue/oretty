//! 辞書ファイルの文字コードを UTF-8 に揃える。UTF-8 と EUC-JP を読む。
//!
//! OS の変換からは文字の対応表だけを取り、バイト列の解釈は自前で行う。
//! 壊れた入力での結果が OS によって変わらないようにするため。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const Error = error{
    OutOfMemory,
    /// UTF-8 でも EUC-JP でもない（ISO-2022-JP など）
    UnsupportedEncoding,
    /// OS に EUC-JP の変換がない
    EucJpUnavailable,
};

const replacement = 0xFFFD;

/// 結果は呼び出し側が解放する。読めない文字は U+FFFD にする。
pub fn toUtf8Alloc(gpa: Allocator, source: []const u8) Error![]u8 {
    if (std.mem.indexOfScalar(u8, source, 0x1B) != null) return error.UnsupportedEncoding;
    const body = if (std.mem.startsWith(u8, source, "\u{FEFF}")) source[3..] else source;
    // EUC-JP の日本語が、全体として偶然 UTF-8 になることはまずない
    if (std.unicode.utf8ValidateSlice(body)) return gpa.dupe(u8, body);

    const table = try EucJp.create(gpa);
    defer gpa.destroy(table);
    return table.decodeAlloc(gpa, body);
}

/// 区と点から文字を得る。どちらも 1 から 94。なければ null
pub fn jisx0208(row: u8, cell: u8) ?u21 {
    if (row < 1 or row > 94 or cell < 1 or cell > 94) return null;
    var source: Source = Source.open() catch return null;
    defer source.close();
    const c = EucJp.standard(source.jisx0208(0xA0 + row, 0xA0 + cell));
    return if (c == 0) null else c;
}

/// JIS の区点から Unicode への対応表。どちらの文字集合も BMP に収まる。0 は未定義。
const EucJp = struct {
    jisx0208: [94 * 94]u16,
    jisx0212: [94 * 94]u16,

    fn create(gpa: Allocator) Error!*EucJp {
        const self = try gpa.create(EucJp);
        errdefer gpa.destroy(self);
        var source: Source = try .open();
        defer source.close();
        for (0..94) |row| for (0..94) |cell| {
            const a: u8 = @intCast(0xA1 + row);
            const b: u8 = @intCast(0xA1 + cell);
            self.jisx0208[row * 94 + cell] = standard(source.jisx0208(a, b));
            self.jisx0212[row * 94 + cell] = standard(source.jisx0212(a, b));
        };
        if (self.lookup(&self.jisx0208, 0xB0, 0xA1) != '亜') return error.EucJpUnavailable;
        return self;
    }

    /// Windows は外字領域にも対応を返す。OS で差が出ないように除く。
    fn standard(c: u16) u16 {
        return if (c >= 0xD800 and c <= 0xF8FF) 0 else c;
    }

    fn lookup(_: *const EucJp, table: *const [94 * 94]u16, a: u8, b: u8) u21 {
        const c = table[@as(usize, a - 0xA1) * 94 + (b - 0xA1)];
        return if (c == 0) replacement else c;
    }

    fn decodeAlloc(self: *const EucJp, gpa: Allocator, source: []const u8) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.ensureTotalCapacity(gpa, source.len + source.len / 2 + 3);
        var i: usize = 0;
        while (i < source.len) {
            const rest = source[i..];
            var len: usize = 1;
            const c: u21 = if (rest[0] < 0x80)
                rest[0]
            else if (rest.len >= 2 and isHigh(rest[0]) and isHigh(rest[1])) blk: {
                len = 2;
                break :blk self.lookup(&self.jisx0208, rest[0], rest[1]);
            } else if (rest.len >= 2 and rest[0] == 0x8E and rest[1] >= 0xA1 and rest[1] <= 0xDF) blk: {
                len = 2;
                break :blk @as(u21, 0xFF61) + (rest[1] - 0xA1); // 半角カナ
            } else if (rest.len >= 3 and rest[0] == 0x8F and isHigh(rest[1]) and isHigh(rest[2])) blk: {
                len = 3;
                break :blk self.lookup(&self.jisx0212, rest[1], rest[2]);
            } else replacement;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(c, &buf) catch unreachable; // 表にサロゲートはない
            try out.appendSlice(gpa, buf[0..n]);
            i += len;
        }
        return out.toOwnedSlice(gpa);
    }
};

fn isHigh(c: u8) bool {
    return c >= 0xA1 and c <= 0xFE;
}

/// 1文字ずつ OS に変換を頼む。対応がなければ 0。
const Source = if (builtin.os.tag == .windows) WindowsSource else IconvSource;

const WindowsSource = struct {
    const code_page = 20932; // JIS X 0208 と 0212
    const MB_ERR_INVALID_CHARS = 8;

    extern "kernel32" fn MultiByteToWideChar(
        code_page: c_uint,
        flags: u32,
        source: [*]const u8,
        source_len: c_int,
        out: [*]u16,
        out_len: c_int,
    ) callconv(.winapi) c_int;

    fn open() Error!WindowsSource {
        return .{};
    }

    fn close(_: WindowsSource) void {}

    fn jisx0208(_: WindowsSource, a: u8, b: u8) u16 {
        return convert(.{ a, b });
    }

    /// このコードページは、補助漢字を「2バイト目の最上位ビットを落とした2バイト」で表す。
    fn jisx0212(_: WindowsSource, a: u8, b: u8) u16 {
        return convert(.{ a, b & 0x7F });
    }

    fn convert(source: [2]u8) u16 {
        var out: [2]u16 = undefined;
        const n = MultiByteToWideChar(code_page, MB_ERR_INVALID_CHARS, &source, source.len, &out, out.len);
        return if (n == 1) out[0] else 0;
    }
};

const IconvSource = struct {
    handle: *anyopaque,

    extern "c" fn iconv_open(to: [*:0]const u8, from: [*:0]const u8) *anyopaque;
    extern "c" fn iconv_close(handle: *anyopaque) c_int;
    extern "c" fn iconv(
        handle: *anyopaque,
        source: ?*[*]const u8,
        source_len: ?*usize,
        out: ?*[*]u8,
        out_len: ?*usize,
    ) usize;

    fn open() Error!IconvSource {
        const handle = iconv_open("UTF-16LE", "EUC-JP");
        if (@intFromPtr(handle) == std.math.maxInt(usize)) return error.EucJpUnavailable;
        return .{ .handle = handle };
    }

    fn close(self: IconvSource) void {
        _ = iconv_close(self.handle);
    }

    fn jisx0208(self: IconvSource, a: u8, b: u8) u16 {
        return self.convert(&.{ a, b });
    }

    fn jisx0212(self: IconvSource, a: u8, b: u8) u16 {
        return self.convert(&.{ 0x8F, a, b });
    }

    fn convert(self: IconvSource, source: []const u8) u16 {
        _ = iconv(self.handle, null, null, null, null); // 前の失敗の状態を消す
        var in = source.ptr;
        var in_len = source.len;
        var buf: [4]u8 = undefined;
        var out: [*]u8 = &buf;
        var out_len: usize = buf.len;
        if (iconv(self.handle, &in, &in_len, &out, &out_len) == std.math.maxInt(usize)) return 0;
        return if (out_len == 2) std.mem.readInt(u16, buf[0..2], .little) else 0;
    }
};

// ---- テスト ----

const testing = std.testing;

fn expectUtf8(expected: []const u8, source: []const u8) !void {
    const actual = try toUtf8Alloc(testing.allocator, source);
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "UTF-8 はそのまま、BOM は外す" {
    try expectUtf8("", "");
    try expectUtf8("漢字 /a/", "漢字 /a/");
    try expectUtf8("漢字", "\u{FEFF}漢字");
}

test "EUC-JP を読む" {
    try expectUtf8("漢字 /a/\n", "\xb4\xc1\xbb\xfa /a/\n");
    // OS によって変わりやすい記号。JIS の標準の対応に揃うこと
    try expectUtf8("〜−‖＼", "\xa1\xc1\xa1\xdd\xa1\xc2\xa1\xc0");
    try expectUtf8("ｱﾝ", "\x8e\xb1\x8e\xdd");
    try expectUtf8("丂", "\x8f\xb0\xa1"); // 補助漢字
}

test "壊れた EUC-JP は U+FFFD にして続ける" {
    try expectUtf8("\u{FFFD}あ", "\xff\xa4\xa2");
    try expectUtf8("あ\u{FFFD}", "\xa4\xa2\xa4");
    try expectUtf8("\u{FFFD}\n", "\xa4\n");
    try expectUtf8("\u{FFFD}あ", "\xfe\xfe\xa4\xa2"); // 未定義の区点と外字
}

test "ISO-2022-JP は断る" {
    try testing.expectError(error.UnsupportedEncoding, toUtf8Alloc(testing.allocator, "\x1b$B4A\x1b(B"));
}

test "でたらめなバイト列でも結果は UTF-8 になる" {
    var prng: std.Random.DefaultPrng = .init(0);
    const table = try EucJp.create(testing.allocator);
    defer testing.allocator.destroy(table);
    for (0..500) |_| {
        var buf: [64]u8 = undefined;
        prng.random().bytes(&buf);
        const text = try table.decodeAlloc(testing.allocator, &buf);
        defer testing.allocator.free(text);
        try testing.expect(std.unicode.utf8ValidateSlice(text));
    }
}
