//! 幅を変えたときの並べ直し。ConPTY と同じ規則であることが前提になる。

const std = @import("std");
const core = @import("core.zig");
const grid_mod = @import("grid.zig");
const grid_test = @import("grid_test.zig");
const Term = grid_test.Term;
const testing = std.testing;
const gpa = testing.allocator;

fn at(line: u64, col: u16) grid_mod.Place {
    return .{ .line = line, .col = col };
}

fn expectCursor(t: *Term, row: u16, col: u16) !void {
    try testing.expectEqual(core.Pos{ .row = row, .col = col }, t.vt.cursor());
}

test "狭めて折り、広げてつなぐ" {
    const t = try Term.create(gpa, 10, 4, 10);
    defer t.destroy();
    t.vt.write("abcdefgh\r\nxy\r\n$ ");
    t.vt.resize(.{ .cols = 5, .rows = 4 });
    try t.expect("abcde~|fgh|xy|$ ");
    try expectCursor(t, 3, 2);
    t.vt.write("l"); // 元の位置から続く
    t.vt.resize(.{ .cols = 3, .rows = 4 });
    try t.expect("abc~|def~#gh|xy|$ l~|");
}

test "カーソルは、前の文字との間を保つ" {
    const t = try Term.create(gpa, 10, 3, 10);
    defer t.destroy();
    t.vt.write("PS C:\\> ");
    t.vt.resize(.{ .cols = 8, .rows = 3 });
    // カーソルのあるセルも中身とみなすので、右端に着いたら次の行へ移る
    try t.expect("PS C:\\> ~||");
    try expectCursor(t, 1, 0);
    t.vt.write("d");
    t.vt.resize(.{ .cols = 10, .rows = 3 });
    try t.expect("PS C:\\> d||");
    try expectCursor(t, 0, 9);
}

test "行末で折り返しを待っているとき" {
    const t = try Term.create(gpa, 4, 3, 10);
    defer t.destroy();
    t.vt.write("abcd");
    t.vt.resize(.{ .cols = 2, .rows = 3 });
    try t.expect("ab~|cd|");
    try expectCursor(t, 1, 1);
    t.vt.write("e"); // d を上書きしない
    try t.expect("ab~|cd~|e");
    t.vt.resize(.{ .cols = 8, .rows = 3 });
    t.vt.write("f");
    try t.expect("abcdef||");
}

test "続きの印は、右端を上書きしても残り、改行で消える" {
    const t = try Term.create(gpa, 4, 3, 10);
    defer t.destroy();
    t.vt.write("abcdef\x1b[1;4HX");
    try t.expect("abcX~|ef|");
    t.vt.write("\r\n");
    try t.expect("abcX|ef|");
}

test "全角文字は割らない" {
    const t = try Term.create(gpa, 8, 3, 10);
    defer t.destroy();
    t.vt.write("a漢字か\u{3099}な");
    t.vt.resize(.{ .cols = 4, .rows = 3 });
    // 右端の1桁が空くが、つなぐときには消える
    try t.expect("a漢~|字か\u{3099}~|な");
    t.vt.resize(.{ .cols = 9, .rows = 3 });
    try t.expect("a漢字か\u{3099}な~||"); // カーソルは次の行
    t.vt.resize(.{ .cols = 1, .rows = 3 });
    try grid_test.checkGrid(&t.grid);
}

test "履歴も並べ直すが、画面とはつながない" {
    const t = try Term.create(gpa, 4, 2, 10);
    defer t.destroy();
    t.vt.write("abcdefghij\r\nx"); // 3行になり、2行が流れ出る
    try t.expect("abcd~|efgh~#ij|x");
    t.vt.resize(.{ .cols = 6, .rows = 2 });
    try t.expect("abcdef~|gh~#ij|x");
    // 続きの印は残るので、コピーするとつながる
    try t.expectText("abcdefghij\nx", at(0, 0), at(3, 6));
    t.vt.resize(.{ .cols = 4, .rows = 2 });
    try t.expect("abcd~|efgh~#ij|x");
}

test "狭めてあふれた分は、上から履歴へ送る" {
    const t = try Term.create(gpa, 6, 3, 2);
    defer t.destroy();
    t.vt.write("abcdef\r\nghijkl\r\nm");
    t.vt.resize(.{ .cols = 2, .rows = 3 });
    // 履歴は2行まで
    try t.expect("ef|gh~#ij~|kl|m");
    try expectCursor(t, 2, 1);
}

test "カーソルより下が長くても、カーソルの行は残る" {
    const t = try Term.create(gpa, 6, 3, 10);
    defer t.destroy();
    t.vt.write("a\r\nbcdefg\r\nhijklm\x1b[H");
    t.vt.resize(.{ .cols = 2, .rows = 3 });
    try t.expect("a|bc~|de~");
    try expectCursor(t, 0, 0);
}

test "目印は文字に付いていく" {
    const t = try Term.create(gpa, 10, 4, 10);
    defer t.destroy();
    t.vt.write("abcdefgh\r\nxyz");
    const g = try t.grid.addMark(at(0, 6));
    const z = try t.grid.addMark(at(1, 2));
    const blank = try t.grid.addMark(at(2, 9));
    t.vt.resize(.{ .cols = 4, .rows = 4 });
    try testing.expectEqual(at(1, 2), t.grid.markPlace(g));
    try testing.expectEqual(at(2, 2), t.grid.markPlace(z));
    try testing.expectEqual(at(3, 3), t.grid.markPlace(blank));
    t.vt.resize(.{ .cols = 20, .rows = 4 });
    try testing.expectEqual(at(0, 6), t.grid.markPlace(g));
    try testing.expectEqual(at(1, 2), t.grid.markPlace(z));
}

test "代替画面の間は、隠れた通常画面だけを並べ直す" {
    const t = try Term.create(gpa, 6, 3, 10);
    defer t.destroy();
    t.vt.write("abcdef\r\n$ \x1b[?1049h\x1b[HABCDEF");
    t.vt.resize(.{ .cols = 3, .rows = 3 });
    try t.expect("ABC||");
    t.vt.write("\x1b[?1049lx");
    try t.expect("abc~|def|$ x");
}

test "色の付いた空白は、入る分だけ残る" {
    const t = try Term.create(gpa, 6, 2, 10);
    defer t.destroy();
    t.vt.write("\x1b[41mab\x1b[K\x1b[m\r\n");
    t.vt.resize(.{ .cols = 4, .rows = 2 });
    try t.expect("ab|");
    try testing.expectEqual(core.Color{ .indexed = 1 }, t.grid.line(0).?.get(3).pen.bg);
}

test "狭めて広げると、文字は元に戻る" {
    var prng: std.Random.DefaultPrng = .init(0x7265666c);
    const random = prng.random();
    for (0..300) |_| {
        const cols = 2 + random.uintLessThan(u16, 30);
        const t = try Term.create(gpa, cols, 6, 1000);
        defer t.destroy();
        for (0..random.uintLessThan(u16, 12)) |_| {
            for (0..random.uintLessThan(u16, 40)) |_| {
                t.vt.write(([_][]const u8{ "a", "漢", "か\u{3099}", "\x1b[31mb\x1b[m", "-" })[random.uintLessThan(usize, 5)]);
            }
            t.vt.write("\r\n");
        }
        t.vt.write("$");
        const end = t.grid.end();
        const before = try t.grid.textAlloc(gpa, at(0, 0), at(end, 0));
        defer gpa.free(before);
        for (0..5) |_| {
            t.vt.resize(.{ .cols = 2 + random.uintLessThan(u16, 40), .rows = 1 + random.uintLessThan(u16, 9) });
            try grid_test.checkGrid(&t.grid);
            const after = try t.grid.textAlloc(gpa, at(0, 0), at(t.grid.end(), 0));
            defer gpa.free(after);
            try testing.expectEqualStrings(std.mem.trimEnd(u8, before, "\n"), std.mem.trimEnd(u8, after, "\n"));
        }
    }
}
