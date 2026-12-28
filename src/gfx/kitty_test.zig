//! 命令の列を、本物の VtCore と Grid と一緒に動かして確かめる。

const std = @import("std");
const testing = std.testing;
const core = @import("../vt/core.zig");
const Grid = @import("../vt/grid.zig").Grid;
const Images = @import("images.zig").Images;
const image_layer = @import("image_layer.zig");

/// 10 列 6 行、1セル 10x20 画素
const Fixture = struct {
    vt: core.VtCore,
    grid: Grid,
    images: Images,
    out: std.ArrayList(u8) = .empty,

    fn init(self: *Fixture, history: usize) !void {
        const gpa = testing.allocator;
        const size: core.Size = .{ .cols = 10, .rows = 6 };
        self.* = .{
            .vt = .init(gpa, .{ .size = size }, .{ .context = self, .send = receive }),
            .grid = try .init(gpa, size, history),
            .images = .init(gpa),
        };
        self.vt.setCellPixels(10, 20);
    }

    fn deinit(self: *Fixture) void {
        self.images.deinit();
        self.grid.deinit();
        self.vt.deinit();
        self.out.deinit(testing.allocator);
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Fixture = @ptrCast(@alignCast(context));
        self.images.applyTo(&self.grid, event);
        if (event == .reply) self.out.appendSlice(testing.allocator, event.reply) catch unreachable;
    }

    fn write(self: *Fixture, bytes: []const u8) void {
        const reply = struct {
            fn f(context: *anyopaque, text: []const u8) void {
                receive(context, .{ .reply = text });
            }
        }.f;
        self.images.write(&self.vt, &self.grid, bytes, .{ 10, 20 }, .{ .context = self, .send = reply });
    }

    /// s x v 画素の灰色の画像を送る
    fn send(self: *Fixture, comptime keys: []const u8, s: u32, v: u32) !void {
        const gpa = testing.allocator;
        const raw = try gpa.alloc(u8, s * v * 3);
        defer gpa.free(raw);
        @memset(raw, 0x80);
        const encoder = std.base64.standard.Encoder;
        const text = try gpa.alloc(u8, encoder.calcSize(raw.len));
        defer gpa.free(text);
        _ = encoder.encode(text, raw);
        const whole = try std.fmt.allocPrint(gpa, "\x1b_G" ++ keys ++ ",f=24,s={d},v={d};{s}\x1b\\", .{ s, v, text });
        defer gpa.free(whole);
        self.write(whole);
    }

    fn expectReply(self: *Fixture, text: []const u8) !void {
        try testing.expectEqualStrings(text, self.out.items);
        self.out.clearRetainingCapacity();
    }

    fn active(self: *Fixture) *image_layer.Layer {
        return self.images.active(&self.grid);
    }

    /// 1つだけ置かれた画像が、画面の何行目から何行目に見えているか
    fn expectRows(self: *Fixture, y0: f32, y1: f32) !void {
        const layer = self.active();
        try testing.expectEqual(1, layer.placements.items.len);
        const q = image_layer.quad(layer.placements.items[0], self.grid.firstVisible(), self.grid.size) orelse return error.TestUnexpectedResult;
        try testing.expectApproxEqAbs(y0, q.y0, 0.001);
        try testing.expectApproxEqAbs(y1, q.y1, 0.001);
    }

    fn expectCount(self: *Fixture, images: usize, placements: usize) !void {
        try testing.expectEqual(images, self.active().images.items.len);
        try testing.expectEqual(placements, self.active().placements.items.len);
    }
};

test "送って置くと、カーソルが画像の右下へ進む" {
    var f: Fixture = undefined;
    try f.init(100);
    defer f.deinit();
    f.write("ab");
    try f.send("a=T,i=7", 30, 40);
    try f.expectReply("\x1b_Gi=7;OK\x1b\\");
    try testing.expectEqual(core.Pos{ .row = 1, .col = 5 }, f.vt.cursor());
    const p = f.active().placements.items[0];
    try testing.expectEqual(0, p.line);
    try testing.expectEqual(2, p.col);
    try testing.expectEqual(2, p.rows);
    try testing.expectEqual(3, p.cols);
    // C=1 なら動かさない。p が同じなら置き換える
    f.write("\x1b_Ga=p,i=7,p=3,C=1\x1b\\\x1b_Ga=p,i=7,p=3,c=4,C=1\x1b\\");
    try f.expectReply("\x1b_Gi=7,p=3;OK\x1b\\\x1b_Gi=7,p=3;OK\x1b\\");
    try testing.expectEqual(core.Pos{ .row = 1, .col = 5 }, f.vt.cursor());
    try f.expectCount(1, 2);
    // 幅 4 セル = 40 画素。縦横比から 53.3 画素 = 2.67 行
    try testing.expectEqual(3, f.active().placements.items[1].rows);
    // 右端を越えるなら、右端で止まる
    f.write("\x1b[1;8H\x1b_Ga=p,i=7,q=1\x1b\\");
    try testing.expectEqual(core.Pos{ .row = 1, .col = 9 }, f.vt.cursor());
}

test "画面の下端で置くと、画面を送ってから次へ進む" {
    var f: Fixture = undefined;
    try f.init(100);
    defer f.deinit();
    f.write("\x1b[6;1H");
    try f.send("a=T,q=2,i=1", 10, 60);
    try f.expectReply("");
    try testing.expectEqual(5, f.vt.cursor().row);
    try testing.expectEqual(2, f.grid.firstVisible());
    try f.expectRows(3, 6);
    // 画面より大きいものも、一緒に流れる
    f.write("\x1b_Ga=d\x1b\\\x1b[H");
    try f.send("a=T,q=2,i=2", 10, 200);
    try f.expectRows(0, 6);
    try testing.expectEqual(6, f.grid.firstVisible());
    try testing.expectEqual(2, f.active().placements.items[0].line);
    f.write("\n\n\n");
    try f.expectRows(0, 3);
}

test "分割した送信、圧縮、問い合わせ" {
    var f: Fixture = undefined;
    try f.init(0);
    defer f.deinit();
    // "\x01\x02\x03\xff" を2回
    f.write("\x1b_Ga=t,i=1,s=1,v=2,m=1;AQID\x1b\\\x1b_Gm=1;/wEC\x1b\\x\x1b_Gm=0;A/8=\x1b\\");
    try f.expectReply("\x1b_Gi=1;OK\x1b\\");
    try testing.expectEqualSlices(u8, "\x01\x02\x03\xff\x01\x02\x03\xff", f.active().find(1).?.pixels);
    // zlib.compress(b"\x01\x02\x03\xff" * 2)
    f.write("\x1b_Ga=t,i=2,s=1,v=2,o=z;eJxjZGL+zwjEAAY6Ags=\x1b\\");
    try f.expectReply("\x1b_Gi=2;OK\x1b\\");
    try testing.expectEqualSlices(u8, "\x01\x02\x03\xff\x01\x02\x03\xff", f.active().find(2).?.pixels);
    // 問い合わせでは、何も残さない
    f.write("\x1b_Ga=q,i=9,s=1,v=1,f=24;AAAA\x1b\\");
    try f.expectReply("\x1b_Gi=9;OK\x1b\\");
    try testing.expect(f.active().find(9) == null);
    // 途中で別の命令が来たら、送りかけは捨てる
    f.write("\x1b_Ga=t,i=5,s=1,v=2,m=1;AQID\x1b\\\x1b_Ga=q,i=9,s=1,v=1,f=24;AAAA\x1b\\");
    try f.expectReply("\x1b_Gi=9;OK\x1b\\");
    try testing.expect(f.active().find(5) == null);
}

test "受け付けないもの" {
    var f: Fixture = undefined;
    try f.init(0);
    defer f.deinit();
    for ([_][2][]const u8{
        .{ "a=q,i=1,t=f,f=100;L2V0Yy9wYXNzd2Q=", "i=1;ENOTSUP:not supported" }, // ファイル
        .{ "a=q,i=1,t=t,f=100;L3RtcC94", "i=1;ENOTSUP:not supported" }, // 読んだ後に消すファイル
        .{ "a=q,i=1,t=s,s=1,v=1;eA==", "i=1;ENOTSUP:not supported" }, // 共有メモリ
        .{ "a=T,i=1,s=2,v=2;AAAA", "i=1;ENODATA:insufficient image data" },
        .{ "a=T,i=1,s=1,v=1;AAAAAAAA", "i=1;EFBIG:image too large" },
        .{ "a=T,i=1,s=4294967295,v=4294967295;AAAA", "i=1;EFBIG:image too large" },
        .{ "a=T,i=1,f=100;AAAA", "i=1;EBADPNG:invalid PNG data" },
        .{ "a=T,i=1,s=1,v=1;****", "i=1;EINVAL:invalid argument" },
        .{ "a=T,i=1,I=2,s=1,v=1;AAAAAA==", "i=1,I=2;EINVAL:invalid argument" },
        .{ "a=p,i=1", "i=1;ENOENT:image not found" },
        .{ "a=f,i=1", "i=1;ENOTSUP:not supported" },
    }) |case| {
        f.write("\x1b_G");
        f.write(case[0]);
        f.write("\x1b\\");
        var buf: [100]u8 = undefined;
        try f.expectReply(try std.fmt.bufPrint(&buf, "\x1b_G{s}\x1b\\", .{case[1]}));
        try f.expectCount(0, 0);
    }
    // 形の壊れたものと、番号のないものには返事をしない
    f.write("\x1b_Ga=T,s=x\x1b\\\x1b_G=\x1b\\\x1b_Ga=T,s=2,v=2;AAAA\x1b\\\x1b_G\x1b\\");
    try f.expectReply("");
}

test "番号の自動割り当て" {
    var f: Fixture = undefined;
    try f.init(0);
    defer f.deinit();
    try f.send("a=t,I=5", 1, 1);
    try f.expectReply("\x1b_Gi=1073741824,I=5;OK\x1b\\");
    try f.send("a=t,I=5", 2, 2);
    try f.expectReply("\x1b_Gi=1073741825,I=5;OK\x1b\\");
    f.write("\x1b_Ga=p,I=5\x1b\\");
    try f.expectReply("\x1b_Gi=1073741825,I=5;OK\x1b\\");
    f.write("\x1b_Ga=d,d=N,I=5\x1b\\");
    try f.expectCount(1, 0);
}

test "スクロールに追従する" {
    var f: Fixture = undefined;
    try f.init(3);
    defer f.deinit();
    try f.send("a=T,i=1,q=2,C=1", 10, 40);
    f.write("\x1b[6;1H\n");
    try f.expectRows(0, 1); // 上半分は履歴へ
    try testing.expectEqual(0, f.active().placements.items[0].line);
    f.write("\n\n\n");
    try f.expectCount(1, 1); // 下の行がまだ履歴にある
    f.write("\n");
    try f.expectCount(1, 0); // 履歴からも消えた。番号のある画像のデータは残る
}

test "範囲内のスクロールでは、範囲の端で切り取る" {
    var f: Fixture = undefined;
    try f.init(10);
    defer f.deinit();
    f.write("\x1b[2;5r\x1b[2;1H");
    try f.send("a=T,i=1,q=2,C=1", 10, 40);
    try f.expectRows(1, 3);
    f.write("\x1b[S");
    try f.expectRows(1, 2);
    const p = f.active().placements.items[0];
    const q = image_layer.quad(p, 0, f.grid.size).?;
    try testing.expectApproxEqAbs(0.5, q.uv0[1], 0.001); // 残ったのは下半分
    f.write("\x1b[3T");
    try f.expectRows(4, 5);
    f.write("\x1b[T");
    try f.expectCount(1, 0);

    // 範囲の外にあるものは動かない
    f.write("\x1b[6;1H");
    try f.send("a=p,i=1,q=2,C=1", 1, 1);
    f.write("\x1b[1;4r\x1b[2S");
    try f.expectRows(5, 6);
    f.write("\x1b[r\x1b[H\x1b[L");
    try f.expectCount(1, 0);
}

test "消去と代替画面" {
    var f: Fixture = undefined;
    try f.init(10);
    defer f.deinit();
    try f.send("a=T,i=1,q=2,C=1", 20, 40);
    f.write("abc\x1b[K\x1b[J\x1b[1J");
    try f.expectCount(1, 1); // 一部の消去では消えない
    f.write("\x1b[?1049h");
    try f.expectCount(0, 0);
    try f.send("a=T,i=1,q=2", 10, 10);
    try f.expectCount(1, 1);
    f.write("\x1b[?1049l");
    try f.expectCount(1, 1);
    try testing.expectEqual(20, f.active().find(1).?.width);
    f.write("\x1b[?1049h");
    try f.expectCount(0, 0); // 毎回新しく始まる
    f.write("\x1b[?1049l\x1b[2J");
    try f.expectCount(1, 0);

    // 履歴だけにあるものは、履歴の消去で消える
    f.write("\x1b[H\x1b_Ga=p,i=1,q=2\x1b\\\x1b[6;1H\n\n");
    try f.expectCount(1, 1);
    f.write("\x1b[3J");
    try f.expectCount(1, 0);
}

test "消す命令" {
    var f: Fixture = undefined;
    try f.init(10);
    defer f.deinit();
    const setup = struct {
        fn run(x: *Fixture) !void {
            x.write("\x1b_Ga=d,d=A\x1b\\\x1b_Ga=d,d=R,x=1,y=99\x1b\\\x1b[H");
            try x.expectCount(0, 0);
            try x.send("a=T,i=1,q=2,C=1", 20, 40); // 列 1-2、行 1-2
            x.write("\x1b[4;4H");
            try x.send("a=T,i=2,p=5,z=-1,q=2,C=1", 20, 20); // 列 4-5、行 4
        }
    }.run;
    for ([_]struct { []const u8, usize, usize }{
        .{ "", 2, 0 },
        .{ ",d=a", 2, 0 },
        .{ ",d=A", 0, 0 },
        .{ ",d=i,i=1", 2, 1 },
        .{ ",d=I,i=1", 1, 1 },
        .{ ",d=i,i=2,p=4", 2, 2 },
        .{ ",d=i,i=2,p=5", 2, 1 },
        .{ ",d=C", 1, 1 },
        .{ ",d=p,x=2,y=2", 2, 1 },
        .{ ",d=p,x=3,y=2", 2, 2 },
        .{ ",d=p", 2, 2 },
        .{ ",d=q,x=4,y=4,z=0", 2, 2 },
        .{ ",d=q,x=4,y=4,z=-1", 2, 1 },
        .{ ",d=r,x=1,y=2", 2, 0 },
        .{ ",d=X,x=5", 1, 1 },
        .{ ",d=y,y=4", 2, 1 },
        .{ ",d=z,z=-1", 2, 1 },
    }) |case| {
        errdefer std.debug.print("a=d{s}\n", .{case[0]});
        try setup(&f);
        f.write("\x1b_Ga=d");
        f.write(case[0]);
        f.write("\x1b\\");
        try f.expectCount(case[1], case[2]);
    }
    // 奥にあるものが先
    try setup(&f);
    try testing.expectEqual(-1, f.active().placements.items[0].z);
}

test "メモリの上限を超えたら、置かれていない古いものから捨てる" {
    var f: Fixture = undefined;
    try f.init(10);
    defer f.deinit();
    f.active().limit = 1000;
    try f.send("a=T,i=1,q=2", 10, 10);
    try f.send("a=t,i=2,q=2", 10, 10);
    try f.send("a=t,i=3,q=2", 10, 10);
    try testing.expect(f.active().find(1) != null and f.active().find(2) == null and f.active().find(3) != null);
    try testing.expectEqual(800, f.active().bytes);
    try f.send("a=t,i=4", 20, 20);
    try f.expectReply("\x1b_Gi=4;EFBIG:image too large\x1b\\");
}

test "画面を縮めても、広げても、画像は中身と一緒に動く" {
    var f: Fixture = undefined;
    try f.init(10);
    defer f.deinit();
    f.write("\x1b[5;1H");
    try f.send("a=T,i=1,q=2", 10, 40);
    f.vt.resize(.{ .cols = 10, .rows = 3 });
    try f.expectRows(1, 3);
    f.vt.resize(.{ .cols = 10, .rows = 6 });
    try f.expectRows(1, 3);
}

test "幅を変えると、画像は左上の文字と一緒に動く" {
    var f: Fixture = undefined;
    try f.init(10);
    defer f.deinit();
    f.write("abcdefgh\r\nxy");
    try f.send("a=T,i=1,q=2", 10, 40);
    f.vt.resize(.{ .cols = 4, .rows = 6 });
    try f.expectRows(2, 4);
    try testing.expectEqual(2, f.active().placements.items[0].col);
    f.vt.resize(.{ .cols = 10, .rows = 6 });
    try f.expectRows(1, 3);
}

test "でたらめな命令と制御列でも落ちない" {
    var f: Fixture = undefined;
    try f.init(5);
    defer f.deinit();
    f.images.layers[0].limit = 5000;
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    const parts = [_][]const u8{
        "\x1b_G",    "\x1b\\",  "a=T",     "a=p",           "a=d",    "a=t",         ",i=1",        ",i=2",
        ",s=1,v=1",  ",f=24",   ",f=100",  ",m=1",          ",m=0",   ";AAAA",       ";AAAAAA==",   ",c=3",
        ",r=2",      ",c=4096", ",r=4000", ",X=9,Y=9",      ",x=1",   ",y=4",        ",w=1",        ",d=A",
        ",d=p",      ",d=r",    ",d=x",    ",z=-5",         ",p=1",   "\x1b[2;4r",   "\x1b[r",      "\x1b[3S",
        "\x1b[2T",   "\x1b[L",  "\x1b[M",  "\n",            "\x1b[H", "\x1b[?1049h", "\x1b[?1049l", "\x1b[2J",
        "\x1b[3J",
        "漢",
        "\x1b[6;9H", ",C=1",    "\x1bc",   ",y=4294967295", ",x=0",   ",o=z",
    };
    for (0..60_000) |i| {
        if (i % 97 == 0) f.vt.resize(.{ .cols = random.intRangeAtMost(u16, 1, 20), .rows = random.intRangeAtMost(u16, 1, 12) });
        if (random.uintLessThan(u8, 4) == 0) {
            f.write("\x1b\\\x1b_Ga=T,i=1,q=2,s=1,v=1;AAAAAA==\x1b\\");
        }
        f.write(parts[random.uintLessThan(usize, parts.len)]);
        for (&f.images.layers) |*layer| {
            var bytes: usize = 0;
            for (layer.images.items) |image| bytes += image.pixels.len;
            try testing.expectEqual(bytes, layer.bytes);
            for (layer.placements.items) |p| {
                try testing.expect(layer.bySerial(p.serial) != null);
                try testing.expect(p.cut_top + p.cut_bottom < p.rows);
                if (image_layer.quad(p, f.grid.firstVisible(), f.grid.size)) |q| {
                    try testing.expect(q.x0 >= 0 and q.y0 >= 0);
                    try testing.expect(q.x1 <= @as(f32, @floatFromInt(f.grid.size.cols)) and q.y1 <= @as(f32, @floatFromInt(f.grid.size.rows)));
                    for (q.uv0 ++ q.uv1) |v| try testing.expect(v >= -0.001 and v <= 1.001);
                }
            }
        }
        f.out.clearRetainingCapacity();
    }
}
