//! 文字の幅（セル数）。
//!
//! 仮の判定。主な範囲だけを大まかに見る。
//! 表を Unicode の公開データから作るまでの間だけ使う（CLAUDE.md の5章）。

const std = @import("std");

/// 0 は前の文字に重なる文字
pub fn provisional(c: u21) u2 {
    return switch (c) {
        0x0300...0x036F, // 結合ダイアクリティカルマーク
        0x200B...0x200F, // 幅のない空白、結合子、方向指定
        0x20D0...0x20FF, // 記号用の結合文字
        0x3099...0x309A, // 結合する濁点と半濁点
        0xFE00...0xFE0F, // 異体字セレクタ
        0xE0100...0xE01EF,
        => 0,
        0x1100...0x115F, // ハングル字母
        0x2E80...0x303E, // 部首、CJK の記号
        0x3041...0x3098,
        0x309B...0xA4CF, // かな、漢字、イ文字
        0xAC00...0xD7A3, // ハングル
        0xF900...0xFAFF,
        0xFE30...0xFE6F,
        0xFF01...0xFF60, // 全角英数
        0xFFE0...0xFFE6,
        0x1F300...0x1F64F, // 絵文字
        0x1F900...0x1F9FF,
        0x20000...0x3FFFD,
        => 2,
        else => 1,
    };
}

test provisional {
    try std.testing.expectEqual(1, provisional('a'));
    try std.testing.expectEqual(2, provisional('漢'));
    try std.testing.expectEqual(2, provisional('ー'));
    try std.testing.expectEqual(1, provisional('ｱ'));
    try std.testing.expectEqual(0, provisional(0x3099));
}
