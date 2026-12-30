//! バイト列を VtCore に通し、簡単な画面の見本に描いて比べる。

const std = @import("std");
const core = @import("core.zig");
const testing = std.testing;
const VtCore = core.VtCore;

/// 通知をそのまま反映するだけの画面。位置と範囲が画面内にあることも確かめる
const Screen = struct {
    const max = 32;
    const Cells = [max][max]u21;
    const tail = 0; // 全角文字の右半分

    vt: VtCore = undefined,
    size: core.Size,
    primary: Cells = @splat(@splat(' ')),
    alternate: Cells = @splat(@splat(' ')),
    alt: bool = false,
    pen: core.Pen = .{},
    log: std.ArrayList(u8) = .empty,
    title: std.ArrayList(u8) = .empty,
    wraps: usize = 0,
    bells: usize = 0,
    scrolled_out: usize = 0,
    events: usize = 0,
    last_cluster: usize = 0,

    fn create(cols: u16, rows: u16) !*Screen {
        const self = try testing.allocator.create(Screen);
        self.* = .{ .size = .{ .cols = cols, .rows = rows } };
        self.vt = .init(testing.allocator, .{ .size = self.size }, .{ .context = self, .send = receive });
        return self;
    }

    fn destroy(self: *Screen) void {
        self.vt.deinit();
        self.log.deinit(testing.allocator);
        self.title.deinit(testing.allocator);
        testing.allocator.destroy(self);
    }

    fn cells(self: *Screen) *Cells {
        return if (self.alt) &self.alternate else &self.primary;
    }

    fn check(ok: bool) void {
        if (!ok) @panic("画面の外を通知した");
    }

    fn checkRect(self: *Screen, r: core.Rect) void {
        check(r.top < r.bottom and r.bottom <= self.size.rows);
        check(r.left < r.right and r.right <= self.size.cols);
    }

    fn move(c: *Cells, r: core.Rect, up: i32, left: i32) void {
        const old = c.*;
        for (r.top..r.bottom) |y| for (r.left..r.right) |x| {
            const sy = @as(i32, @intCast(y)) + up;
            const sx = @as(i32, @intCast(x)) + left;
            const inside = sy >= r.top and sy < r.bottom and sx >= r.left and sx < r.right;
            c[y][x] = if (inside) old[@intCast(sy)][@intCast(sx)] else ' ';
        };
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Screen = @ptrCast(@alignCast(context));
        self.events += 1;
        switch (event) {
            .put => |p| {
                check(p.width >= 1 and p.text.len >= 1);
                check(p.pos.row < self.size.rows and p.pos.col + p.width <= self.size.cols);
                self.cells()[p.pos.row][p.pos.col] = p.text[0];
                if (p.width == 2) self.cells()[p.pos.row][p.pos.col + 1] = tail;
                self.last_cluster = p.text.len;
            },
            .wrap => |w| {
                check(w.row < self.size.rows);
                self.wraps += @intFromBool(w.on);
            },
            .scroll => |s| {
                self.checkRect(s.rect);
                check(@abs(s.up) <= s.rect.bottom - s.rect.top and @abs(s.left) <= s.rect.right - s.rect.left);
                if (!self.alt and s.rect.top == 0 and s.up > 0) self.scrolled_out += @intCast(s.up);
                move(self.cells(), s.rect, s.up, s.left);
            },
            .erase => |e| {
                self.checkRect(e.rect);
                for (e.rect.top..e.rect.bottom) |y| @memset(self.cells()[y][e.rect.left..e.rect.right], ' ');
            },
            .clear_scrollback => self.scrolled_out = 0,
            .pen => |p| self.pen = p,
            .bell => self.bells += 1,
            .clipboard_too_long => self.log.append(testing.allocator, '!') catch @panic("メモリ不足"),
            .link => {},
            .prop => |p| switch (p) {
                .alt_screen => |on| self.alt = on,
                .title => |t| {
                    self.title.clearRetainingCapacity();
                    self.title.appendSlice(testing.allocator, t) catch @panic("メモリ不足");
                },
                .title_push => self.log.append(testing.allocator, '+') catch @panic("メモリ不足"),
                .title_pop => self.log.append(testing.allocator, '-') catch @panic("メモリ不足"),
                else => {},
            },
            .mark => |m| {
                check(m.row < self.size.rows);
                self.log.print(testing.allocator, "{t}{d} ", .{ m.part, m.row }) catch @panic("メモリ不足");
            },
            .cwd => |cwd| switch (cwd) {
                inline else => |text| self.log.appendSlice(testing.allocator, text) catch @panic("メモリ不足"),
            },
            .reply, .clipboard => |bytes| self.log.appendSlice(testing.allocator, bytes) catch @panic("メモリ不足"),
            .resize => |r| {
                const whole: core.Rect = .{ .top = 0, .left = 0, .bottom = self.size.rows, .right = self.size.cols };
                check(r.up_primary < self.size.rows and r.up_alternate < self.size.rows);
                move(&self.primary, whole, r.up_primary, 0);
                move(&self.alternate, whole, r.up_alternate, 0);
                self.size = r.size;
                for ([_]*Cells{ &self.primary, &self.alternate }) |c| for (0..max) |y| for (0..max) |x| {
                    if (y >= r.size.rows or x >= r.size.cols) c[y][x] = ' ';
                };
            },
        }
        self.checkCursor();
    }

    fn checkCursor(self: *Screen) void {
        const c = self.vt.cursor();
        check(c.row < self.vt.state.size.rows and c.col < self.vt.state.size.cols);
    }

    fn write(self: *Screen, bytes: []const u8) void {
        self.vt.write(bytes);
        self.checkCursor();
    }

    /// 行は `|` で区切る。行末の空白と、末尾の空行は省く
    fn expect(self: *Screen, expected: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        for (0..self.size.rows) |y| {
            if (y > 0) try out.append(testing.allocator, '|');
            const start = out.items.len;
            for (self.cells()[y][0..self.size.cols]) |c| {
                if (c != tail) try out.print(testing.allocator, "{u}", .{c});
            }
            while (out.items.len > start and out.items[out.items.len - 1] == ' ') out.items.len -= 1;
        }
        try testing.expectEqualStrings(expected, std.mem.trimEnd(u8, out.items, "|"));
    }

    fn expectCursor(self: *Screen, row: u16, col: u16) !void {
        try testing.expectEqual(core.Pos{ .row = row, .col = col }, self.vt.cursor());
    }

    fn expectReply(self: *Screen, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, self.log.items);
        self.log.clearRetainingCapacity();
    }
};

/// 入力、期待する画面、カーソルの行と桁。画面は10桁5行
const Case = struct { []const u8, []const u8, u16, u16 };

fn run(cases: []const Case) !void {
    for (cases) |c| {
        errdefer std.debug.print("入力: {f}\n", .{std.ascii.hexEscape(c[0], .lower)});
        const s = try Screen.create(10, 5);
        defer s.destroy();
        s.write(c[0]);
        try s.expect(c[1]);
        try s.expectCursor(c[2], c[3]);
    }
}

const five = "1\r\n2\r\n3\r\n4\r\n5";

test "文字と折り返し" {
    try run(&.{
        .{ "ab\r\ncd", "ab|cd", 1, 2 },
        .{ "0123456789", "0123456789", 0, 9 }, // 折り返しは次の文字まで待つ
        .{ "0123456789a", "0123456789|a", 1, 1 },
        .{ "0123456789\r\na", "0123456789|a", 1, 1 },
        .{ "漢字", "漢字", 0, 4 },
        .{ "012345678漢", "012345678|漢", 1, 2 }, // 全角は行末で割らない
        .{ "\x1b[?7l0123456789ab", "012345678b", 0, 9 },
        .{ "\x1b[?7l012345678漢", "01234567漢", 0, 9 },
        .{ "abc\x1b[1G\x1b[4hX", "Xabc", 0, 1 },
        .{ five ++ "\r\n6", "2|3|4|5|6", 4, 1 },
    });
}

test "折り返した行を知らせる" {
    const s = try Screen.create(4, 3);
    defer s.destroy();
    s.write("abcdef\r\ng");
    try testing.expectEqual(1, s.wraps);
}

test "結合文字は前の文字に重ねる" {
    const s = try Screen.create(10, 2);
    defer s.destroy();
    s.write("か\u{3099}");
    try testing.expectEqual(2, s.last_cluster);
    try s.expectCursor(0, 2);
    s.write("\x1b[31m\u{3099}"); // 色の変更を挟んでもよい
    try testing.expectEqual(3, s.last_cluster);
    const before = s.events;
    s.write("\r\u{3099}"); // 重ねる相手がない
    try testing.expectEqual(before, s.events);
    s.write("a" ++ "\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}\u{0301}");
    try testing.expectEqual(8, s.last_cluster);
}

test "ConPTY に合わせると、行頭の結合文字は1セルになる" {
    const s = try Screen.create(10, 2);
    defer s.destroy();
    s.vt.state.lone_mark_cell = true;
    s.write("\u{0301}\u{0302}");
    try testing.expectEqual(3, s.last_cluster); // 空白に重ねる
    try s.expectCursor(0, 1);
    s.write("\x1b[1;5H\u{0301}"); // 行頭でなければ進まない
    try s.expectCursor(0, 4);
}

test "カーソルの移動" {
    try run(&.{
        .{ "\x1b[3;4H", "", 2, 3 },
        .{ "\x1b[99;99H", "", 4, 9 },
        .{ "\x1b[0;0H", "", 0, 0 },
        .{ "\x1b[3;4H\x1b[A\x1b[2D", "", 1, 1 },
        .{ "\x1b[3;4H\x1b[99A\x1b[99D", "", 0, 0 },
        .{ "\x1b[65535B\x1b[65535C\x1b[65535B\x1b[65535C", "", 4, 9 },
        .{ "\x1b[3;4H\x1b[E", "", 3, 0 },
        .{ "\x1b[3;4H\x1b[F", "", 1, 0 },
        .{ "\x1b[3;4H\x1b[7G\x1b[2d", "", 1, 6 },
        .{ "abc\x08\x08X", "aXc", 0, 2 },
        .{ "0123456789\x08X", "01234567X9", 0, 9 },
        .{ "\tX", "        X", 0, 9 },
        .{ "\t\t\tX", "         X", 0, 9 },
        .{ "\x1b[4G\x1bH\r\tX", "   X", 0, 4 },
        .{ "\x1b[3g\tX", "         X", 0, 9 },
        .{ "\t\x1b[ZX", "X", 0, 1 },
    });
}

test "カーソルの保存" {
    try run(&.{
        .{ "ab\x1b7\r\ncd\x1b8X", "abX|cd", 0, 3 },
        .{ "ab\x1b[s\r\ncd\x1b[uX", "abX|cd", 0, 3 },
        .{ "0123456789\x1b7\x1b[H\x1b8a", "0123456789|a", 1, 1 },
        .{ "ab\x1b8X", "Xb", 0, 1 }, // 保存していなければ左上
    });
}

test "消去" {
    const text = "abc\r\ndef\r\nghi\x1b[2;2H";
    try run(&.{
        .{ text ++ "\x1b[J", "abc|d", 1, 1 },
        .{ text ++ "\x1b[1J", "|  f|ghi", 1, 1 },
        .{ text ++ "\x1b[2J", "", 1, 1 },
        .{ text ++ "\x1b[K", "abc|d|ghi", 1, 1 },
        .{ text ++ "\x1b[1K", "abc|  f|ghi", 1, 1 },
        .{ text ++ "\x1b[2K", "abc||ghi", 1, 1 },
        .{ text ++ "\x1b[X", "abc|d f|ghi", 1, 1 },
        .{ text ++ "\x1b[65535X", "abc|d|ghi", 1, 1 },
    });
}

test "挿入と削除" {
    const text = "abc\r\ndef\r\nghi\x1b[2;2H";
    try run(&.{
        .{ text ++ "\x1b[2@", "abc|d  ef|ghi", 1, 1 },
        .{ text ++ "\x1b[P", "abc|df|ghi", 1, 1 },
        .{ text ++ "\x1b[65535P", "abc|d|ghi", 1, 1 },
        .{ text ++ "\x1b[L", "abc||def|ghi", 1, 0 },
        .{ text ++ "\x1b[M", "abc|ghi", 1, 0 },
        .{ text ++ "\x1b[65535M", "abc", 1, 0 },
    });
}

test "スクロール範囲" {
    const region = five ++ "\x1b[2;4r";
    try run(&.{
        .{ region, "1|2|3|4|5", 0, 0 },
        .{ region ++ "\x1b[4;1H\nX", "1|3|4|X|5", 3, 1 },
        .{ region ++ "\x1b[2;1H\x1bMX", "1|X|2|3|5", 1, 1 },
        .{ region ++ "\x1b[S", "1|3|4||5", 0, 0 },
        .{ region ++ "\x1b[99T", "1||||5", 0, 0 },
        .{ region ++ "\x1b[5;1H\nX", "1|2|3|4|X", 4, 1 }, // 範囲の下では動かさない
        .{ region ++ "\x1b[3;1H\x1b[99A", "1|2|3|4|5", 1, 0 },
        .{ region ++ "\x1b[3;1H\x1b[99B", "1|2|3|4|5", 3, 0 },
        .{ region ++ "\x1b[H\x1b[M", "1|2|3|4|5", 0, 0 }, // 範囲の外の行削除
        .{ region ++ "\x1b[?6h\x1b[99;1HX", "1|2|3|X|5", 3, 1 },
        .{ "\x1b[4;2r\n\n\n\n\nX", "||||X", 4, 1 }, // 逆さの範囲は無視する
        .{ "\x1b[99;99r\nX", "|X", 1, 1 },
    });
}

test "REP" {
    try run(&.{
        .{ "a\x1b[3b", "aaaa", 0, 4 },
        .{ "漢\x1b[2b", "漢漢漢", 0, 6 },
        .{ "a\r\x1b[3b", "a", 0, 0 }, // 直前が文字でなければ何もしない
    });
}

test "文字集合" {
    try run(&.{
        .{ "\x1b(0lqk\x1b(Bq", "┌─┐q", 0, 4 },
        .{ "\x1b)0a\x0ex\x0fx", "a│x", 0, 3 },
        .{ "\x1b#8\x1b[2;1H\x1b[J", "EEEEEEEEEE", 1, 0 },
    });
}

test "代替画面" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("abc\x1b[?1049h");
    try testing.expect(s.vt.modes().alt_screen);
    try s.expect("");
    s.write("\x1b[3;3Hxyz\x1b[?1049h"); // 二重の指定は何もしない
    try s.expect("||  xyz");
    s.write("\x1b[?1049l");
    try s.expect("abc");
    try s.expectCursor(0, 3);
    s.write("\x1b[2;2H\x1b[?1049l");
    try s.expectCursor(1, 1);
}

test "SGR" {
    const Sgr = struct { []const u8, core.Pen };
    for ([_]Sgr{
        .{ "\x1b[1;3;31;102m", .{ .bold = true, .italic = true, .fg = .{ .indexed = 1 }, .bg = .{ .indexed = 10 } } },
        .{ "\x1b[1;31m\x1b[m", .{} },
        .{ "\x1b[1;2;4m\x1b[22;24m", .{} },
        .{ "\x1b[38;5;200;1m", .{ .fg = .{ .indexed = 200 }, .bold = true } },
        .{ "\x1b[38;2;1;2;3;48;5;4m", .{ .fg = .{ .rgb = .{ 1, 2, 3 } }, .bg = .{ .indexed = 4 } } },
        .{ "\x1b[38:2:1:2:3;1m", .{ .fg = .{ .rgb = .{ 1, 2, 3 } }, .bold = true } },
        .{ "\x1b[38:2::1:2:3m", .{ .fg = .{ .rgb = .{ 1, 2, 3 } } } },
        .{ "\x1b[4:3;58:5:9m", .{ .underline = .curly, .underline_color = .{ .indexed = 9 } } },
        .{ "\x1b[4:3m\x1b[4:0m", .{} },
        .{ "\x1b[38;5;256m", .{} }, // 範囲外は無視する
        .{ "\x1b[38m\x1b[38;5m\x1b[38;2;1m\x1b[38:2m\x1b[38:5m", .{} },
        .{ "\x1b[>4;1m\x1b[?1m", .{} }, // 別の機能
    }) |c| {
        errdefer std.debug.print("入力: {f}\n", .{std.ascii.hexEscape(c[0], .lower)});
        const s = try Screen.create(10, 5);
        defer s.destroy();
        s.write(c[0]);
        try testing.expectEqual(c[1], s.vt.state.pen);
        try testing.expectEqual(c[1], s.pen);
    }
}

test "Kitty キーボードの設定を、画面ごとに重ねる" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b[?u\x1b[>1u\x1b[?u\x1b[>0u\x1b[?u\x1b[<u\x1b[?u");
    try s.expectReply("\x1b[?0u\x1b[?1u\x1b[?0u\x1b[?1u");
    try testing.expect(s.vt.modes().kitty_keys);
    s.write("\x1b[?1049h\x1b[?u\x1b[=31u\x1b[?u"); // 使えるフラグだけが残る
    try s.expectReply("\x1b[?0u\x1b[?1u");
    s.write("\x1b[=1;3u\x1b[?u\x1b[=1;2u\x1b[?u\x1b[=8;2u\x1b[?u");
    try s.expectReply("\x1b[?0u\x1b[?1u\x1b[?1u");
    s.write("\x1b[<99u\x1b[?u\x1b[<u\x1b[?u\x1b[?1049l\x1b[?u");
    try s.expectReply("\x1b[?0u\x1b[?0u\x1b[?1u");
    try testing.expect(s.vt.modes().kitty_keys);
    for (0..40) |_| s.write("\x1b[>1u");
    s.write("\x1b[<15u\x1b[?u\x1b[<u\x1b[?u");
    try s.expectReply("\x1b[?1u\x1b[?0u");
    s.write("\x1b[>1u\x1bc\x1b[?u");
    try s.expectReply("\x1b[?0u");
    // 印のない u は、カーソルを戻す命令のまま
    s.write("\x1b[2;3H\x1b[s\x1b[H\x1b[u");
    try s.expectCursor(1, 2);
}

test "問い合わせへの返事" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b[5n\x1b[3;4H\x1b[6n");
    try s.expectReply("\x1b[0n\x1b[3;4R");
    s.write("\x1b[2;4r\x1b[?6h\x1b[6n\x1b[?6l\x1b[r");
    try s.expectReply("\x1b[1;1R");
    s.write("\x1b[c\x1b[0c\x1b[>c");
    try s.expectReply("\x1b[?62;22c\x1b[?62;22c\x1b[>1;400;0c");
    s.write("\x1b[?2004$p\x1b[?2004h\x1b[?2004$p\x1b[?9999$p\x1b[4$p");
    try s.expectReply("\x1b[?2004;2$y\x1b[?2004;1$y\x1b[?9999;0$y\x1b[4;2$y");
    s.write("\x1b[14t\x1b[18t");
    try s.expectReply("\x1b[8;5;10t"); // 画素数を知らなければ答えない
    s.vt.setCellPixels(8, 16);
    s.write("\x1b[14t\x1b[16t");
    try s.expectReply("\x1b[4;80;80t\x1b[6;16;8t");
    s.vt.setDefaultColors(.{ 1, 2, 3 }, .{ 0x1d, 0x20, 0x21 }, @splat(.{ 4, 5, 6 }));
    s.write("\x1b]11;?\x07");
    try s.expectReply("\x1b]11;rgb:1d1d/2020/2121\x1b\\");
    s.write("\x1bP$qr\x1b\\\x1b[5 q\x1bP$q q\x1b\\\x1bP$qm\x1b\\");
    try s.expectReply("\x1bP1$r1;5r\x1b\\\x1bP1$r5 q\x1b\\\x1bP0$r\x1b\\");
    s.write("\x1b]52;c;?\x07\x1b]52;;?\x07"); // クリップボードの中身は渡さない
    try s.expectReply("");
}

test "クリップボードへの書き込み" {
    const s: *Screen = try .create(10, 5);
    defer s.destroy();
    s.write("\x1b]52;c;YQ==\x07\x1b]52;;Yg==\x1b\\\x1b]52;pc;Yw==\x07");
    try s.expectReply("YQ==Yg==Yw==");
    // 選択範囲だけ、中身がない、形が違う
    s.write("\x1b]52;p;YQ==\x07\x1b]52;c;\x07\x1b]52;YQ==\x07");
    try s.expectReply("");
    // 長すぎるものは、捨てたことだけ知らせる。ほかの OSC と、選択範囲だけへの書き込みでは知らせない
    s.vt.parser.max_string = 8;
    s.write("\x1b]52;c;YWFhYWFh\x07\x1b]52;p;YWFhYWFh\x07\x1b]2;aaaaaaaaaa\x07");
    try s.expectReply("!");
}

test "題名を積む、戻す" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b[22;0t\x1b[23;0t\x1b[22t\x1b[22;2t\x1b[23;1t");
    try s.expectReply("+-++-");
    s.write("\x1b[22;9t\x1b[21t\x1b[>22t");
    try s.expectReply("");
}

test "色を変える" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    const Rgb = @import("palette.zig").Rgb;
    s.vt.setDefaultColors(.{ 1, 1, 1 }, .{ 2, 2, 2 }, @splat(.{ 3, 3, 3 }));
    const p = s.vt.palette();
    s.write("\x1b]4;1;?;200;rgb:ff/80/00;200;?\x07");
    try s.expectReply("\x1b]4;1;rgb:0303/0303/0303\x1b\\\x1b]4;200;rgb:ffff/8080/0000\x1b\\");
    s.write("\x1b]12;?\x07"); // 変えていなければ、文字の色
    try s.expectReply("\x1b]12;rgb:0101/0101/0101\x1b\\");
    s.write("\x1b]10;#102030;#405060;rgb:7/8/9\x07\x1b]11;?;?\x07");
    try s.expectReply("\x1b]11;rgb:4040/5050/6060\x1b\\\x1b]12;rgb:7777/8888/9999\x1b\\");
    // 配色を変えても、アプリが変えた色は残る
    s.vt.setDefaultColors(.{ 9, 9, 9 }, .{ 9, 9, 9 }, @splat(.{ 9, 9, 9 }));
    try testing.expectEqual(Rgb{ 0x10, 0x20, 0x30 }, p.get(256));
    try testing.expectEqual(Rgb{ 9, 9, 9 }, p.get(1));
    s.write("\x1b]110\x07\x1b]111;\x07\x1b]112\x1b\\\x1b]4;1;#ffffff;2;#ffffff\x07\x1b]104;1;x;300\x07");
    for ([_]u16{ 256, 257, 258, 1 }) |slot| try testing.expectEqual(Rgb{ 9, 9, 9 }, p.get(slot));
    try testing.expectEqual(Rgb{ 255, 255, 255 }, p.get(2));
    s.write("\x1b]104\x07");
    try testing.expectEqual(Rgb{ 9, 9, 9 }, p.get(2));
    // 読めないもの
    s.write("\x1b]4\x07\x1b]4;\x07\x1b]4;1\x07\x1b]4;256;#ffffff\x07\x1b]4;1;red\x07\x1b]10\x07\x1b]10;\x07\x1b]13;?\x07");
    try s.expectReply("");
    for (p.changed) |c| try testing.expectEqual(null, c);
    // 並べた問い合わせに、いくらでも答えはしない
    s.write("\x1b]4;");
    for (0..300) |_| s.write("0;?;");
    s.write("\x07");
    try testing.expectEqual(256, std.mem.count(u8, s.log.items, "\x1b]4;0;"));
    s.log.clearRetainingCapacity();
    s.write("\x1b]11;#ffffff\x07\x1bc");
    for (p.changed) |c| try testing.expectEqual(null, c);
}

test "描き直しの途中" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b[?2026h\x1b[?2026$p");
    try s.expectReply("\x1b[?2026;1$y");
    try testing.expect(s.vt.modes().synchronized);
    s.write("\x1b[?2026l");
    try testing.expect(!s.vt.modes().synchronized);
    // 途中で終わったアプリの後始末
    s.write("\x1b[?2026h\x1b[!p");
    try testing.expect(!s.vt.modes().synchronized);
}

test "プロンプトの目印" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b]133;A;aid=1\x07$ \x1b]133;B\x07ls\r\n\x1b]133;C\x07x\r\n\x1b]133;D;0\x07");
    try s.expectReply("prompt0 input0 output1 ");
    s.write("\x1b]133;A;k=s\x07\x1b]133;\x07\x1b]133;AB\x07\x1b]133;Z\x07");
    try s.expectReply("");
}

test "作業フォルダ" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b]7;file://pc/a;b\x07");
    try s.expectReply("file://pc/a;b");
    s.write("\x1b]9;9;\"C:\\a\"\x1b\\");
    try s.expectReply("\"C:\\a\"");
    // 通知と進み具合
    s.write("\x1b]9;hello\x07\x1b]9;4;1;50\x07");
    try s.expectReply("");
}

test "タイトルとベル" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b]0;日本語;x\x07\x07");
    try testing.expectEqualStrings("日本語;x", s.title.items);
    try testing.expectEqual(1, s.bells);
    // 1 と 2 も同じ扱い
    s.write("\x1b]1;一\x07");
    try testing.expectEqualStrings("一", s.title.items);
    s.write("\x1b]2;日本語;x\x07");
    try testing.expectEqualStrings("日本語;x", s.title.items);
    s.write("\x1b]2;\xff\x07"); // 不正な UTF-8 は使わない
    try testing.expectEqualStrings("日本語;x", s.title.items);
}

test "初期化" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b[?1049h\x1b[31mab\x1b[2;3r\x1b[?6h\x1b[?1003h\x1b[?25l\x1bc");
    try testing.expectEqual(core.Modes{}, s.vt.modes());
    try testing.expectEqual(core.Pen{}, s.pen);
    try s.expect("");
    try s.expectCursor(0, 0);
    s.write(five ++ "\r\n6");
    try s.expect("2|3|4|5|6");
    s.write("\x1b[2;3r\x1b[3;3H\x1b[!p"); // DECSTR はカーソルを動かさない
    try s.expectCursor(2, 2);
    try testing.expectEqual(5, s.vt.state.bottom);
}

test "大きさの変更" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write(five);
    s.vt.resize(.{ .cols = 10, .rows = 3 }); // カーソルの行を残す
    try s.expect("3|4|5");
    try s.expectCursor(2, 1);
    s.vt.resize(.{ .cols = 10, .rows = 5 });
    try s.expect("3|4|5");
    s.vt.resize(.{ .cols = 0, .rows = 0 });
    try s.expectCursor(0, 0);
    s.write("漢a"); // 1桁の画面に全角は置けない
    try s.expect("a");
}

test "代替画面の間に縮めても、戻ったときに通常画面のカーソルが合う" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write(five ++ "\x1b[?1049h\x1b[H");
    s.vt.resize(.{ .cols = 10, .rows = 3 });
    s.write("\x1b[?1049lX");
    try s.expect("3|4|5X");
    try s.expectCursor(2, 2);
}

// third_party/AUDIT.md の libvterm の欠陥。番号は表のもの。1、4、7 は parser.zig にある

test "監査2: 文字を出す前の REP は止まる" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    s.write("\x1b[5b\u{3099}\x1b[65535b");
    try testing.expectEqual(0, s.events);
}

test "監査3: C1 の文字でカーソルが負にならない" {
    const s = try Screen.create(10, 5);
    defer s.destroy();
    for (0..100) |_| s.write("\xc2\x80");
    s.write("\x1bH\x1b[g");
    try s.expectCursor(0, 0);
}

test "監査5: スクロール範囲を設定した後に縮める" {
    const s = try Screen.create(10, 24);
    defer s.destroy();
    s.write("\x1b[20;24r");
    s.vt.resize(.{ .cols = 10, .rows = 10 });
    s.write("\x1b[S\x1b[10;1H\nX"); // 範囲が残っていれば、画面の外を動かす
    try s.expectCursor(9, 1);
}

test "監査6: カーソルを保存した後に縮める" {
    const s = try Screen.create(20, 24);
    defer s.destroy();
    s.write("\x1b[24;20H\x1b7\x1b[H");
    s.vt.resize(.{ .cols = 10, .rows = 10 });
    s.write("\x1b8");
    try s.expectCursor(9, 9);
    s.write("x\x1bH");
}

test "監査8: 広げた後の行と桁も使える" {
    const s = try Screen.create(4, 2);
    defer s.destroy();
    s.vt.resize(.{ .cols = 32, .rows = 32 });
    s.write("\x1b[32;32Hx\x1bH\ny");
    try s.expectCursor(31, 31);
}

/// 任意の入力と大きさの変更を混ぜる。画面の外を通知すれば Screen が落とす
fn hammer(random: std.Random, input: []u8) !void {
    const parts = [_][]const u8{
        "\x1b[", "\x1b[?",  "\x1b]",   "\x1bP",    "\x1b\\",   ";",        ":",     "\x1b[?1049h", "\x1b[?1049l", "\x1b7",   "\x1b8",
        "\x1bM", "\x1bH",   "\n",      "\r",       "\t",
        "漢",
        "か\u{3099}",
        "a",     "\x1b[4h", "\x1b[4l", "\x1b[?6h", "\x1b[?7l", "\x1b[?7h", "\x1bc", "\x1b[!p",     "\x1b#8",      "\x1b[3g", "65535",
        "0",
    };
    const s = try Screen.create(1 + random.uintLessThan(u16, 32), 1 + random.uintLessThan(u16, 32));
    defer s.destroy();
    for (input) |byte| switch (byte % 8) {
        0 => s.vt.resize(.{ .cols = random.uintAtMost(u16, 32), .rows = random.uintAtMost(u16, 32) }),
        1, 2 => s.write(parts[random.uintLessThan(usize, parts.len)]),
        3, 4 => {
            var buf: [32]u8 = undefined;
            s.write(try std.fmt.bufPrint(&buf, "\x1b[{d};{d}{c}", .{
                random.uintLessThan(u16, 40),
                random.uintLessThan(u16, 40),
                0x40 + random.uintLessThan(u8, 0x3F),
            }));
        },
        else => s.write(&.{byte}),
    };
}

test "でたらめな入力と大きさの変更" {
    var prng: std.Random.DefaultPrng = .init(0x73746174);
    const random = prng.random();
    for (0..2000) |_| {
        var buf: [200]u8 = undefined;
        random.bytes(&buf);
        try hammer(random, &buf);
    }
}

fn fuzzOne(_: void, smith: *testing.Smith) !void {
    var buf: [512]u8 = undefined;
    const len = smith.slice(&buf);
    var prng: std.Random.DefaultPrng = .init(len);
    try hammer(prng.random(), buf[0..len]);
}

test "ファズ" {
    try testing.fuzz({}, fuzzOne, .{});
}
