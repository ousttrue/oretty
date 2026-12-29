//! 幅に合わせて行を並べ直す。
//!
//! 折り返しの印でつながった行を1本とみなし、新しい幅で折り直す。
//! 末尾の空白は中身に数えない。ConPTY も自分の画面を同じ規則で並べ直すので、
//! 結果がずれると、その後の文字の位置が合わなくなる。

const std = @import("std");
const Allocator = std.mem.Allocator;
const line_mod = @import("line.zig");
const Line = line_mod.Line;
const Row = line_mod.Row;

/// 中身のある桁数。続きのある行では、全角文字を次の行へ送って空いた桁だけを除く
pub fn contentLength(line: Line) usize {
    var len = line.cells.len;
    while (len > 0) : (len -= 1) {
        const cell = line.cells[len - 1];
        if (cell.kind != .narrow or !(cell.char == 0 or (cell.char == ' ' and !line.wrapped))) break;
    }
    return len;
}

/// 前の行の一部が、どこへ移ったか。古い位置の順に並べる
pub const Piece = struct {
    old_line: u64,
    new_line: u64,
    old_col: u16,
    new_col: u16,
};

/// 行を順に受け取り、cols 桁の行を作る
pub const Flow = struct {
    gpa: Allocator,
    cols: u16,
    /// できた行。取り出してもよい。番号は made で数える
    out: std.Deque(Row) = .empty,
    /// これまでにできた行の数
    made: u64 = 0,
    pieces: *std.ArrayList(Piece),
    /// 作りかけの行
    row: Row = .{},
    col: u16 = 0,
    open: bool = false,

    pub fn deinit(self: *Flow) void {
        while (self.out.popFront()) |row| {
            var r = row;
            r.deinit(self.gpa);
        }
        self.out.deinit(self.gpa);
        self.row.deinit(self.gpa);
    }

    /// length は中身の桁数で、記録のある桁より多くてもよい（空白とみなす）
    pub fn add(self: *Flow, line: Line, number: u64, length: usize) Allocator.Error!void {
        var from: usize = 0;
        while (true) {
            if (self.col >= self.cols) try self.finish(true);
            const fits = @min(length - from, self.cols - self.col);
            var n = fits;
            // 全角文字は割らずに、次の行へ送る
            if (n > 0 and isWide(line, from + n - 1)) n -= 1;
            if (n == 0 and fits > 0) {
                if (self.cols > 1) {
                    try self.finish(true);
                    continue;
                }
                n = 1; // 1桁の画面には置けないので、空白になる
            }
            try self.begin();
            if (from == 0) self.row.marks = self.row.marks.with(line.marks);
            try self.pieces.append(self.gpa, .{
                .old_line = number,
                .old_col = @intCast(from),
                .new_line = self.made,
                .new_col = self.col,
            });
            self.row.copy(self.gpa, self.col, line, from, from + n);
            from += n;
            self.col += @intCast(n);
            if (from >= length) break;
        }
        if (line.wrapped) return;
        // 色の付いた空白は、右端まで入る分だけ残す
        const rest = @min(line.cells.len -| from, self.cols - self.col);
        self.row.copy(self.gpa, self.col, line, from, from + rest);
        try self.finish(false);
    }

    /// 作りかけの行を終える。続きが別の場所にあるなら、印を付ける
    pub fn end(self: *Flow, wrapped: bool) Allocator.Error!void {
        if (self.open) try self.finish(wrapped);
    }

    fn begin(self: *Flow) Allocator.Error!void {
        if (self.open) return;
        try self.row.ensure(self.gpa, self.cols);
        self.open = true;
    }

    fn finish(self: *Flow, wrapped: bool) Allocator.Error!void {
        try self.begin();
        self.row.wrapped = wrapped;
        try self.out.pushBack(self.gpa, self.row);
        self.row = .{};
        self.col = 0;
        self.open = false;
        self.made += 1;
    }

    fn isWide(line: Line, col: usize) bool {
        return col < line.cells.len and line.cells[col].kind == .wide;
    }
};
