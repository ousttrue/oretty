//! @embedFile は、自分のフォルダより上のファイルを読めないので、ここに置く。

/// 漢字の四角号碼
pub const four_corner = @embedFile("FourCornerCode.txt");
