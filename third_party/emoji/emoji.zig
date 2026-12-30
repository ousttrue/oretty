//! @embedFile は、自分のフォルダより上のファイルを読めないので、ここに置く。

/// 絵文字の一覧と、英語の名前
pub const list = @embedFile("emoji-test.txt");
/// 英語の別名と、日本語の読み
pub const dictionary = @embedFile("SKK-JISYO.emoji");
