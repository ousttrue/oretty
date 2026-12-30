//! ひらがなとカタカナの変換。かな以外の文字はそのまま通す。

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Kana = enum { hiragana, katakana };

const dakuten = '゛';

/// `text` は UTF-8 であること。`う゛` は `ヴ` の1文字にする。
pub fn appendKatakana(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| {
        const converted: u21 = switch (c) {
            'う' => blk: {
                const rest = it;
                if (it.nextCodepoint() == dakuten) break :blk 'ヴ';
                it = rest;
                break :blk 'ウ';
            },
            'ぁ'...'い', 'ぅ', 'ぇ'...'ゖ', 'ゝ', 'ゞ' => c + 0x60,
            else => c,
        };
        try appendCodepoint(gpa, out, converted);
    }
}

/// `text` は UTF-8 であること。`ヴ` は `う゛` にする。
/// `ヵ` `ヶ` は、対応するひらがながほぼ使われないのでそのまま残す。
pub fn appendHiragana(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| switch (c) {
        'ヴ' => try out.appendSlice(gpa, "う゛"),
        'ァ'...'ン', 'ヽ', 'ヾ' => try appendCodepoint(gpa, out, c - 0x60),
        else => try appendCodepoint(gpa, out, c),
    };
}

/// 半角カナ。ァ から ヴ までの順で、濁点と半濁点は別の文字になる。
/// 半角にない ヮ ヰ ヱ ヵ ヶ は、一番近いもので代える
const halfwidth = blk: {
    const text = "ｧ ｱ ｨ ｲ ｩ ｳ ｪ ｴ ｫ ｵ ｶ ｶﾞ ｷ ｷﾞ ｸ ｸﾞ ｹ ｹﾞ ｺ ｺﾞ ｻ ｻﾞ ｼ ｼﾞ ｽ ｽﾞ ｾ ｾﾞ ｿ ｿﾞ ﾀ ﾀﾞ ﾁ ﾁﾞ ｯ ﾂ ﾂﾞ ﾃ ﾃﾞ ﾄ ﾄﾞ ﾅ ﾆ ﾇ ﾈ ﾉ " ++
        "ﾊ ﾊﾞ ﾊﾟ ﾋ ﾋﾞ ﾋﾟ ﾌ ﾌﾞ ﾌﾟ ﾍ ﾍﾞ ﾍﾟ ﾎ ﾎﾞ ﾎﾟ ﾏ ﾐ ﾑ ﾒ ﾓ ｬ ﾔ ｭ ﾕ ｮ ﾖ ﾗ ﾘ ﾙ ﾚ ﾛ ﾜ ﾜ ｲ ｴ ｦ ﾝ ｳﾞ ｶ ｹ";
    @setEvalBranchQuota(10_000);
    var out: ['ヶ' - 'ァ' + 1][]const u8 = undefined;
    var it = std.mem.splitScalar(u8, text, ' ');
    for (&out) |*item| item.* = it.next().?;
    if (it.next() != null) @compileError("数が合わない");
    break :blk out;
};

/// ひらがな、カタカナ、かなと一緒に使う記号と、全角の英数字を半角にする。`text` は UTF-8 であること。
pub fn appendHalfwidth(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| switch (c) {
        'ぁ'...'ゖ' => try out.appendSlice(gpa, halfwidth[c - 'ぁ']),
        'ァ'...'ヶ' => try out.appendSlice(gpa, halfwidth[c - 'ァ']),
        '。' => try out.appendSlice(gpa, "｡"),
        '「' => try out.appendSlice(gpa, "｢"),
        '」' => try out.appendSlice(gpa, "｣"),
        '、' => try out.appendSlice(gpa, "､"),
        '・' => try out.appendSlice(gpa, "･"),
        'ー' => try out.appendSlice(gpa, "ｰ"),
        '゛' => try out.appendSlice(gpa, "ﾞ"),
        '゜' => try out.appendSlice(gpa, "ﾟ"),
        '！'...'～' => try appendCodepoint(gpa, out, c - '！' + '!'),
        else => try appendCodepoint(gpa, out, c),
    };
}

/// 半角カナを、辞書で探すためのひらがなにする。`text` は UTF-8 であること。
pub fn appendHiraganaFromHalfwidth(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    var rest = text;
    while (rest.len > 0) {
        const len = std.unicode.utf8ByteSequenceLength(rest[0]) catch unreachable;
        const c = std.unicode.utf8Decode(rest[0..len]) catch unreachable;
        // 濁点までを1文字とみなせるものを優先する。`ﾜ` などは、先に出る普通の字になる
        var best: ?u21 = null;
        var best_len: usize = 0;
        if (c >= 'ｦ' and c <= 'ﾝ') for (halfwidth, 'ァ'..) |half, full| {
            if (half.len > best_len and std.mem.startsWith(u8, rest, half) and full != 'ヮ') {
                best = @intCast(full);
                best_len = half.len;
            }
        };
        if (best) |full| {
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(full, &buf) catch unreachable;
            try appendHiragana(gpa, out, buf[0..n]);
            rest = rest[best_len..];
            continue;
        }
        try appendCodepoint(gpa, out, switch (c) {
            '｡' => '。',
            '｢' => '「',
            '｣' => '」',
            '､' => '、',
            '･' => '・',
            'ｰ' => 'ー',
            'ﾞ' => '゛',
            'ﾟ' => '゜',
            else => c,
        });
        rest = rest[len..];
    }
}

pub fn appendCodepoint(gpa: Allocator, out: *std.ArrayList(u8), c: u21) Allocator.Error!void {
    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(c, &buf) catch return; // サロゲートは文字ではないので捨てる
    try out.appendSlice(gpa, buf[0..len]);
}

test "半角カナ" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try appendHalfwidth(gpa, &out, "がっこう、パーティー「ヴ」う゛をヮヵ・漢A？。");
    try std.testing.expectEqualStrings("ｶﾞｯｺｳ､ﾊﾟｰﾃｨｰ｢ｳﾞ｣ｳﾞｦﾜｶ･漢A?｡", out.items);
    out.clearRetainingCapacity();
    try appendHiraganaFromHalfwidth(gpa, &out, "ｶﾞｯｺｳ､ﾊﾟｰﾃｨｰ｢ｳﾞ｣ﾜｲｴｦﾝ･漢Aﾞ");
    try std.testing.expectEqualStrings("がっこう、ぱーてぃー「う゛」わいえをん・漢A゛", out.items);
    // 半角にして戻しても、ふつうのひらがなは変わらない
    for ('ぁ'..'ん' + 1) |i| {
        const c: u21 = @intCast(i);
        if (c == 'ゎ' or c == 'ゐ' or c == 'ゑ') continue;
        var buf: [4]u8 = undefined;
        const text = buf[0..try std.unicode.utf8Encode(c, &buf)];
        var half: std.ArrayList(u8) = .empty;
        defer half.deinit(gpa);
        try appendHalfwidth(gpa, &half, text);
        out.clearRetainingCapacity();
        try appendHiraganaFromHalfwidth(gpa, &out, half.items);
        try std.testing.expectEqualStrings(text, out.items);
    }
}

test "ひらがなとカタカナの変換" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try appendKatakana(gpa, &out, "ぁあうんゔう゛ぁゝー漢A、ウ");
    try std.testing.expectEqualStrings("ァアウンヴヴァヽー漢A、ウ", out.items);
    out.clearRetainingCapacity();
    try appendHiragana(gpa, &out, "ァアウンヴァヽヶー漢A、う");
    try std.testing.expectEqualStrings("ぁあうんう゛ぁゝヶー漢A、う", out.items);
}
