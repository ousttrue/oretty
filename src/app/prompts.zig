//! シェルが付けた目印（OSC 133）から、プロンプトとコマンドの出力を探す。

const std = @import("std");
const Grid = @import("../vt/grid.zig").Grid;
const contentLength = @import("../vt/reflow.zig").contentLength;

/// number より前のプロンプト
pub fn previous(grid: *const Grid, number: u64) ?u64 {
    var n = @min(number, grid.end());
    while (n > grid.oldest()) {
        n -= 1;
        if (grid.line(n).?.marks.prompt) return n;
    }
    return null;
}

/// number より後のプロンプト
pub fn next(grid: *const Grid, number: u64) ?u64 {
    var n = @max(number + 1, grid.oldest());
    while (n < grid.end()) : (n += 1) if (grid.line(n).?.marks.prompt) return n;
    return null;
}

/// 最初と最後の行
pub const Output = struct { first: u64, last: u64 };

/// number の行にあるコマンドの出力。まだ何も出していなければ、その前のコマンドのもの
pub fn outputAt(grid: *const Grid, number: u64) ?Output {
    var prompt = previous(grid, number + 1);
    while (prompt) |p| : (prompt = previous(grid, p)) if (outputOf(grid, p)) |found| return found;
    return null;
}

fn outputOf(grid: *const Grid, prompt: u64) ?Output {
    const end = next(grid, prompt) orelse grid.end();
    // 何も出さなかったコマンドでは、始まりの目印と次のプロンプトが同じ行に付く
    if (end < grid.end() and grid.line(end).?.marks.output) return null;
    var first = for (prompt + 1..end) |n| {
        if (grid.line(n).?.marks.output) break n;
    } else blk: {
        // 始まりを知らせないシェルでは、コマンドを打った行の次から
        var input = prompt;
        for (prompt..end) |n| if (grid.line(n).?.marks.input) {
            input = n;
        };
        while (input + 1 < end and grid.line(input).?.wrapped) input += 1;
        break :blk input + 1;
    };
    var last = end;
    while (first < last and isBlank(grid, first)) first += 1;
    while (last > first and isBlank(grid, last - 1)) last -= 1;
    return if (first < last) .{ .first = first, .last = last - 1 } else null;
}

fn isBlank(grid: *const Grid, number: u64) bool {
    return contentLength(grid.line(number).?) == 0;
}

const testing = std.testing;
const Term = @import("../vt/grid_test.zig").Term;

test "プロンプトと出力を探す" {
    const t = try Term.create(testing.allocator, 12, 6, 100);
    defer t.destroy();
    const a = "\x1b]133;A\x07";
    const b = "\x1b]133;B\x07";
    const c = "\x1b]133;C\x07";
    // 0-1 がプロンプト、2-3 が出力、4 のコマンドは何も出さない、5 は始まりを知らせず、6-8 が出力、9 が今のプロンプト
    t.vt.write(a ++ "dir\r\n$ " ++ b ++ "ls\r\n" ++ c ++ "x\r\ny\r\n");
    t.vt.write(a ++ "$ " ++ b ++ "cd\r\n" ++ c);
    t.vt.write(a ++ "$ " ++ b ++ "make\r\n\r\nok\r\n\r\n");
    t.vt.write(a ++ "$ " ++ b);
    const g = &t.grid;
    try testing.expectEqual(null, previous(g, 0));
    try testing.expectEqual(0, previous(g, 4).?);
    try testing.expectEqual(4, next(g, 0).?);
    try testing.expectEqual(5, next(g, 4).?);
    try testing.expectEqual(9, next(g, 5).?);
    try testing.expectEqual(null, next(g, 9));
    try testing.expectEqual(Output{ .first = 2, .last = 3 }, outputAt(g, 0).?);
    try testing.expectEqual(Output{ .first = 2, .last = 3 }, outputAt(g, 3).?);
    try testing.expectEqual(Output{ .first = 2, .last = 3 }, outputAt(g, 4).?);
    try testing.expectEqual(Output{ .first = 7, .last = 7 }, outputAt(g, 6).?);
    try testing.expectEqual(Output{ .first = 7, .last = 7 }, outputAt(g, 9).?);
    // 幅を変えても付いてくる。長い行は折れる
    t.vt.write("0123456789");
    t.vt.resize(.{ .cols = 4, .rows = 6 });
    try testing.expectEqual(10, next(g, 5).?);
    try testing.expectEqual(Output{ .first = 8, .last = 8 }, outputAt(g, 12).?);
    // 消した行からは、目印も消える
    t.vt.write("\x1b[H\x1b[2J\x1b[3J");
    try testing.expectEqual(null, previous(g, g.end()));
    try testing.expectEqual(null, outputAt(g, g.end()));
}
