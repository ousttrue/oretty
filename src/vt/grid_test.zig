const std = @import("std");
const core = @import("core.zig");
const grid_mod = @import("grid.zig");
const Grid = grid_mod.Grid;
const testing = std.testing;

/// VtCore と Grid をつないだもの
pub const Term = struct {
    vt: core.VtCore,
    grid: Grid,

    pub fn create(gpa: std.mem.Allocator, cols: u16, rows: u16, history: usize) !*Term {
        const self = try testing.allocator.create(Term);
        errdefer testing.allocator.destroy(self);
        const size: core.Size = .{ .cols = cols, .rows = rows };
        self.grid = try .init(gpa, size, history);
        self.vt = .init(gpa, .{ .size = size }, .{ .context = &self.grid, .send = receive });
        return self;
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const grid: *Grid = @ptrCast(@alignCast(context));
        grid.apply(event);
    }

    pub fn destroy(self: *Term) void {
        self.vt.deinit();
        self.grid.deinit();
        testing.allocator.destroy(self);
    }

    /// 行を `|` で区切る。履歴と画面の境目は `#`。空白のセルは `.`、行末の空白は省く。折り返しの印は `~`
    pub fn expect(self: *Term, expected: []const u8) !void {
        const g = &self.grid;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        for (g.oldest()..g.end()) |n| {
            if (n == g.firstVisible() and n > g.oldest()) {
                try out.append(testing.allocator, '#');
            } else if (n > g.oldest()) try out.append(testing.allocator, '|');
            const l = g.line(n).?;
            const start = out.items.len;
            for (0..g.size.cols) |col| {
                const v = l.get(col);
                if (v.width == 0) continue;
                try out.print(testing.allocator, "{u}", .{if (v.char == 0) '.' else v.char});
                for (v.rest) |c| try out.print(testing.allocator, "{u}", .{c});
            }
            while (out.items.len > start and out.items[out.items.len - 1] == '.') out.items.len -= 1;
            if (l.wrapped) try out.append(testing.allocator, '~');
        }
        try testing.expectEqualStrings(expected, out.items);
    }

    pub fn expectText(self: *Term, expected: []const u8, from: grid_mod.Place, to: grid_mod.Place) !void {
        const text = try self.grid.textAlloc(testing.allocator, from, to);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }
};

fn at(line: u64, col: u16) grid_mod.Place {
    return .{ .line = line, .col = col };
}

test "画像の目印は、空白としてコピーする" {
    const t = try Term.create(testing.allocator, 6, 2, 10);
    defer t.destroy();
    t.vt.write("a\u{10EEEE}\u{305}\u{305}b\u{10EEEE}\u{305}");
    try t.expectText("a b", at(0, 0), at(0, 5));
}

test "文字と属性" {
    const t = try Term.create(testing.allocator, 6, 2, 10);
    defer t.destroy();
    t.vt.write("a\x1b[1;31m漢\x1b[m b");
    try t.expect("a漢 b|");
    const l = t.grid.line(0).?;
    try testing.expectEqual(core.Pen{}, l.get(0).pen);
    try testing.expectEqual(core.Pen{ .bold = true, .fg = .{ .indexed = 1 } }, l.get(1).pen);
    try testing.expectEqual(2, l.get(1).width);
    try testing.expectEqual(0, l.get(2).width);
    try testing.expectEqual(core.Pen{}, l.get(3).pen);
}

test "消した所には背景色だけが残る" {
    const t = try Term.create(testing.allocator, 6, 2, 10);
    defer t.destroy();
    t.vt.write("\x1b[1;4;44mab\x1b[K");
    try testing.expectEqual(core.Pen{ .bg = .{ .indexed = 4 } }, t.grid.line(0).?.get(5).pen);
}

test "全角文字の片側に書くと、残りは空白になる" {
    const t = try Term.create(testing.allocator, 6, 1, 0);
    defer t.destroy();
    t.vt.write("漢字\x1b[2Gx");
    try t.expect(".x字");
    t.vt.write("\x1b[3Gy");
    try t.expect(".xy");
    t.vt.write("\r漢字語\x1b[2G漢");
    try t.expect(".漢.語");
    t.vt.write("\r漢字語\x1b[4G\x1b[K");
    try t.expect("漢");
    t.vt.write("\r漢字語\x1b[1G\x1b[P"); // 1桁だけ左へ詰める
    try t.expect(".字語");
    t.vt.write("\r漢字語\x1b[1G\x1b[@");
    try t.expect(".漢字");
}

test "結合文字は、動かしても付いてくる" {
    const t = try Term.create(testing.allocator, 6, 1, 0);
    defer t.destroy();
    t.vt.write("か\u{3099}x\u{0301}");
    try t.expect("か\u{3099}x\u{0301}");
    t.vt.write("\r\x1b[@");
    try t.expect(".か\u{3099}x\u{0301}");
    t.vt.write("\x1b[2P");
    try t.expect(".x\u{0301}");
    t.vt.write("\x1b[2Gy");
    try t.expect(".y");
    try testing.expectEqual(0, t.grid.primary.rows[0].extras.items.len);
}

test "保護した文字は、選択的な消去で残る" {
    const t = try Term.create(testing.allocator, 6, 1, 0);
    defer t.destroy();
    t.vt.write("a\x1b[1\"qb\x1b[0\"qc\x1b[?2K");
    try t.expect(".b");
    t.vt.write("\x1b[2K");
    try t.expect("");
}

test "履歴と行番号" {
    const t = try Term.create(testing.allocator, 6, 2, 3);
    defer t.destroy();
    t.vt.write("1\r\n2\r\n3");
    try t.expect("1#2|3");
    try testing.expectEqual(1, t.grid.firstVisible());
    t.vt.write("\r\n4\r\n5\r\n6");
    try t.expect("2|3|4#5|6"); // 上限を超えた分は捨てる
    try testing.expectEqual(1, t.grid.oldest());
    try testing.expectEqual(null, t.grid.line(0));
    try testing.expectEqual('3', t.grid.line(2).?.get(0).char); // 番号は変わらない
    t.vt.write("\x1b[3J");
    try t.expect("5|6");
    try testing.expectEqual(4, t.grid.oldest());
}

test "履歴に積むのは、通常画面の最上行からのスクロールだけ" {
    const t = try Term.create(testing.allocator, 6, 3, 10);
    defer t.destroy();
    t.vt.write("1\r\n2\r\n3\x1b[2;3r\x1b[3;1H\n\n");
    try t.expect("1||");
    t.vt.write("\x1b[1;2r\x1b[2;1Ha\n");
    try t.expect("1#a||");
    t.vt.write("\x1b[r\x1b[?1049h\x1b[Hx\n\n\n\n");
    try t.expect("||");
    t.vt.write("\x1b[?1049l");
    try t.expect("1#a||");
}

test "折り返しの印" {
    const t = try Term.create(testing.allocator, 3, 3, 10);
    defer t.destroy();
    t.vt.write("abcdefgh");
    try t.expect("abc~|def~|gh");
    t.vt.write("\r\n\r\n");
    try t.expect("abc~|def~#gh||");
    t.vt.write("\x1b[H\x1bM"); // 間に行が入ると、つながりは切れる
    try t.expect("abc~|def#|gh|");
    t.vt.write("\x1b[2J\x1b[HabcdX\x1b[1;2H\x1b[K");
    try t.expect("abc~|def#a|dX|");
}

test "文字の取り出し" {
    const t = try Term.create(testing.allocator, 5, 4, 10);
    defer t.destroy();
    t.vt.write("ab  \r\nabcd漢字 か\u{3099}\r\n\x1b[3Cx");
    try t.expect("ab  #abcd~|漢字 ~|か\u{3099}|...x");
    try t.expectText("ab\nabcd漢字 か\u{3099}\n   x", at(0, 0), at(4, 5));
    try t.expectText("cd漢", at(1, 2), at(2, 2));
    try t.expectText("漢字", at(2, 1), at(2, 3)); // 全角の途中から
    try t.expectText("", at(3, 0), at(2, 0));
    try t.expectText("   x", at(4, 0), at(99, 0));
}

test "目印は中身と一緒に動く" {
    const t = try Term.create(testing.allocator, 6, 4, 2);
    defer t.destroy();
    const g = &t.grid;
    t.vt.write("1\r\n2\r\n3\r\n4");
    const m = [_]grid_mod.MarkId{ try g.addMark(at(0, 0)), try g.addMark(at(1, 0)), try g.addMark(at(2, 0)), try g.addMark(at(3, 0)) };
    const Case = struct { []const u8, [4]?u64 };
    for ([_]Case{
        .{ "\n", .{ 0, 1, 2, 3 } }, // 全体のスクロールでは番号が変わらない
        .{ "\x1b[2;3r\x1b[3;1H\n", .{ 0, 1, null, 2 } }, // 画面の2行目から3行目
        .{ "\x1b[2;1H\x1bM", .{ 0, 1, null, 3 } },
        .{ "\x1b[1;2r\x1b[2;1H\n", .{ 0, 1, null, 4 } }, // 範囲より下の行は、見た目が動かず番号が進む
        .{ "\x1b[r\x1b[4;1H\n", .{ null, 1, null, 4 } }, // 履歴から消えた
        .{ "\x1b[?1049h", .{ null, null, null, null } },
        .{ "\x1b[?1049l", .{ null, 1, null, 4 } },
        .{ "\x1b[3J", .{ null, null, null, 4 } },
    }) |c| {
        errdefer std.debug.print("入力: {f}\n", .{std.ascii.hexEscape(c[0], .lower)});
        t.vt.write(c[0]);
        for (m, c[1]) |id, expected| {
            const p = g.markPlace(id);
            try testing.expectEqual(expected, if (p) |x| x.line else null);
        }
        if (g.markPlace(m[3])) |p| if (!g.alternate_active) {
            try testing.expectEqual('4', g.line(p.line).?.get(0).char);
        };
    }
    g.removeMark(m[0]);
    try testing.expectEqual(m[0], try g.addMark(at(5, 1))); // 番号を使い回す
}

test "目印は横にも動く" {
    const t = try Term.create(testing.allocator, 6, 1, 0);
    defer t.destroy();
    t.vt.write("abc");
    const m = try t.grid.addMark(at(0, 2));
    t.vt.write("\r\x1b[2@");
    try testing.expectEqual(at(0, 4), t.grid.markPlace(m));
    t.vt.write("\x1b[P");
    try testing.expectEqual(at(0, 3), t.grid.markPlace(m));
    t.vt.write("\x1b[9P");
    try testing.expectEqual(null, t.grid.markPlace(m));
}

test "大きさの変更" {
    const t = try Term.create(testing.allocator, 6, 4, 10);
    defer t.destroy();
    t.vt.write("1\r\nabcdef\r\n3\r\n4");
    const m = try t.grid.addMark(at(3, 0));
    t.vt.resize(.{ .cols = 3, .rows = 2 });
    try t.expect("1|abc~|def#3|4");
    try testing.expectEqual(at(4, 0), t.grid.markPlace(m));
    t.vt.resize(.{ .cols = 6, .rows = 3 });
    try t.expect("1|abcdef#3|4|");
    try testing.expectEqual(at(3, 0), t.grid.markPlace(m));
}

test "縮めて消えた行は、広げても戻らない" {
    const t = try Term.create(testing.allocator, 4, 4, 0);
    defer t.destroy();
    t.vt.write("1\r\n2\r\n3\r\n4\x1b[H");
    const m = try t.grid.addMark(at(3, 0));
    t.vt.resize(.{ .cols = 4, .rows = 2 });
    t.vt.resize(.{ .cols = 4, .rows = 4 });
    try t.expect("1|2||");
    try testing.expectEqual(null, t.grid.markPlace(m));
}

test "色を何度も変えても、属性の表は伸び続けない" {
    const t = try Term.create(testing.allocator, 8, 1, 0);
    defer t.destroy();
    var buf: [64]u8 = undefined;
    for (0..5000) |i| t.vt.write(try std.fmt.bufPrint(&buf, "\x1b[38;2;{d};{d};0m\x1b[{d}Gx", .{ i % 256, i / 256, i % 8 + 1 }));
    try testing.expect(t.grid.primary.rows[0].styles.items.len <= 8 * 2 + 16);
    try testing.expectEqual(core.Color{ .rgb = .{ 4999 % 256, 4999 / 256, 0 } }, t.grid.line(0).?.get(4999 % 8).pen.fg);
}

/// 中身のつじつまが合っていること
pub fn checkGrid(g: *const Grid) !void {
    for ([_]*const @TypeOf(g.primary){ &g.primary, &g.alternate }) |screen| {
        try testing.expect(screen.rows.len >= g.size.rows);
        for (screen.rows) |*row| {
            try testing.expect(row.cells.len >= g.size.cols);
            var extras: usize = 0;
            for (row.cells, 0..) |c, col| {
                try testing.expect(c.style <= row.styles.items.len);
                if (c.kind == .wide) try testing.expect(col + 1 < row.cells.len and row.cells[col + 1].kind == .tail);
                if (c.kind == .tail) try testing.expect(col > 0 and row.cells[col - 1].kind == .wide);
                if (c.extra) {
                    extras += 1;
                    try testing.expect(row.line(@intCast(row.cells.len)).get(col).rest.len > 0);
                }
            }
            try testing.expectEqual(extras, row.extras.items.len);
        }
    }
    try testing.expect(g.history.len <= g.max_history);
}

fn hammer(gpa: std.mem.Allocator, random: std.Random, steps: usize) !void {
    const parts = [_][]const u8{
        "漢",
        "か\u{3099}",
        "a",
        "x\u{0301}",
        "\r",
        "\n",
        "\x1b[31m",
        "\x1b[42m",
        "\x1b[m",
        "\x1b[4h",
        "\x1b[4l",
        "\x1bM",
        "\x1b[1\"q",
        "\x1b[0\"q",
        "\x1b[?1049h",
        "\x1b[?1049l",
        "\x1b[3J",
        "\x1b[?2J",
        "\x1b]133;A\x07",
        "\x1b]133;C\x07",
        "abcdefghijk",
    };
    const t = Term.create(gpa, 1 + random.uintLessThan(u16, 12), 1 + random.uintLessThan(u16, 8), random.uintLessThan(usize, 6)) catch return;
    defer t.destroy();
    for (0..steps) |_| {
        switch (random.uintLessThan(u8, 8)) {
            0 => t.vt.resize(.{ .cols = 1 + random.uintLessThan(u16, 12), .rows = 1 + random.uintLessThan(u16, 8) }),
            1 => _ = t.grid.addMark(at(t.grid.oldest() + random.uintLessThan(u64, 12), random.uintLessThan(u16, 12))) catch {},
            2, 3 => {
                const finals = "@ABCDGHJKLMPSTXbr";
                var buf: [32]u8 = undefined;
                t.vt.write(try std.fmt.bufPrint(&buf, "\x1b[{d};{d}{c}", .{
                    random.uintLessThan(u16, 9), random.uintLessThan(u16, 13), finals[random.uintLessThan(usize, finals.len)],
                }));
            },
            else => t.vt.write(parts[random.uintLessThan(usize, parts.len)]),
        }
        try checkGrid(&t.grid);
    }
    const text = t.grid.textAlloc(gpa, at(0, random.uintLessThan(u16, 12)), at(t.grid.end(), 3)) catch return;
    defer gpa.free(text);
    try testing.expect(std.unicode.utf8ValidateSlice(text));
}

test "でたらめな操作" {
    var prng: std.Random.DefaultPrng = .init(0x67726964);
    for (0..400) |_| try hammer(testing.allocator, prng.random(), 80);
}

test "メモリが足りなくても、壊れずに動き続ける" {
    var prng: std.Random.DefaultPrng = .init(0x6f6f6d);
    for (0..400) |_| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = prng.random().uintLessThan(usize, 120) });
        try hammer(failing.allocator(), prng.random(), 80);
    }
}
