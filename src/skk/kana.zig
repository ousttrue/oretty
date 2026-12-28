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

pub fn appendCodepoint(gpa: Allocator, out: *std.ArrayList(u8), c: u21) Allocator.Error!void {
    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(c, &buf) catch return; // サロゲートは文字ではないので捨てる
    try out.appendSlice(gpa, buf[0..len]);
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
