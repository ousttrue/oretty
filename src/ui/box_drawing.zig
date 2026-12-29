//! 罫線とブロック要素（U+2500–259F）、プロンプトの区切り（U+E0B0–E0BF。矢印、半円、斜め）を、フォントを使わずに描く。
//!
//! セルの端までぴったり描くので、隣とのあいだに隙間が出ない。

const std = @import("std");

pub fn covers(c: u21) bool {
    return (c >= 0x2500 and c <= 0x259F) or (c >= 0xE0B0 and c <= 0xE0BF);
}

/// 左、右、上、下の線の種類。0 なし、1 細い、2 太い、3 二重。空はここで扱わない文字
const arms = blk: {
    @setEvalBranchQuota(10_000);
    const text =
        "1100 2200 0011 0022 .... .... .... .... .... .... .... .... 0101 0201 0102 0202 " ++ // 2500
        "1001 2001 1002 2002 0110 0210 0120 0220 1010 2010 1020 2020 0111 0211 0121 0112 " ++ // 2510
        "0122 0221 0212 0222 1011 2011 1021 1012 1022 2021 2012 2022 1101 2101 1201 2201 " ++ // 2520
        "1102 2102 1202 2202 1110 2110 1210 2210 1120 2120 1220 2220 1111 2111 1211 2211 " ++ // 2530
        "1121 1112 1122 2121 1221 2112 1212 2221 2212 2122 1222 2222 .... .... .... .... " ++ // 2540
        "3300 0033 0301 0103 0303 3001 1003 3003 0310 0130 0330 3010 1030 3030 0311 0133 " ++ // 2550
        "0333 3011 1033 3033 3301 1103 3303 3310 1130 3330 3311 1133 3333 .... .... .... " ++ // 2560
        ".... .... .... .... 1000 0010 0100 0001 2000 0020 0200 0002 1200 0012 2100 0021 "; // 2570
    var out: [128][4]u8 = undefined;
    for (&out, 0..) |*entry, i| for (entry, 0..) |*arm, k| {
        const c = text[i * 5 + k];
        arm.* = if (c == '.') 0 else c - '0';
    };
    break :blk out;
};

/// (x, y) は左上で整数。sink.rect(x0, y0, x1, y1, alpha) を呼ぶ。alpha は 0 から 1
pub fn draw(c: u21, x: f32, y: f32, w: f32, h: f32, sink: anytype) void {
    std.debug.assert(covers(c));
    const cell: Cell = .init(x, y, w, h);
    switch (c) {
        0x2504, 0x2505 => cell.dashes(sink, 3, true, c & 1 == 1),
        0x2506, 0x2507 => cell.dashes(sink, 3, false, c & 1 == 1),
        0x2508, 0x2509 => cell.dashes(sink, 4, true, c & 1 == 1),
        0x250A, 0x250B => cell.dashes(sink, 4, false, c & 1 == 1),
        0x254C, 0x254D => cell.dashes(sink, 2, true, c & 1 == 1),
        0x254E, 0x254F => cell.dashes(sink, 2, false, c & 1 == 1),
        0x256D => cell.arc(sink, 1, 1),
        0x256E => cell.arc(sink, -1, 1),
        0x256F => cell.arc(sink, -1, -1),
        0x2570 => cell.arc(sink, 1, -1),
        0x2571 => cell.diagonal(sink, true),
        0x2572 => cell.diagonal(sink, false),
        0x2573 => {
            cell.diagonal(sink, true);
            cell.diagonal(sink, false);
        },
        0x2580...0x259F => cell.block(sink, c),
        0xE0B0 => cell.fill(sink, .arrow, false),
        0xE0B1 => cell.chevron(sink, false),
        0xE0B2 => cell.fill(sink, .arrow, true),
        0xE0B3 => cell.chevron(sink, true),
        0xE0B4 => cell.fill(sink, .round, false),
        0xE0B5 => cell.bow(sink, false),
        0xE0B6 => cell.fill(sink, .round, true),
        0xE0B7 => cell.bow(sink, true),
        0xE0B8 => cell.fill(sink, .lower, false),
        0xE0BA => cell.fill(sink, .lower, true),
        0xE0BC => cell.fill(sink, .upper, false),
        0xE0BE => cell.fill(sink, .upper, true),
        0xE0B9, 0xE0BF => cell.diagonal(sink, false),
        0xE0BB, 0xE0BD => cell.diagonal(sink, true),
        else => cell.lines(sink, arms[c - 0x2500]),
    }
}

const Cell = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    /// 細い線の太さ
    t: f32,
    /// 太い線の太さ。中心が細い線とそろうように、差を偶数にする
    heavy: f32,

    fn init(x: f32, y: f32, w: f32, h: f32) Cell {
        const t = @max(1, @round(w / 9));
        return .{ .x = x, .y = y, .w = w, .h = h, .t = t, .heavy = t + 2 * @max(1, @floor(t / 2)) };
    }

    fn thickness(self: Cell, kind: u8) f32 {
        return if (kind == 2) self.heavy else self.t;
    }

    /// 太さ t の線を中央に置くときの、始まりの位置
    fn center(origin: f32, length: f32, base: f32, t: f32) f32 {
        return origin + @floor((length - base) / 2) - (t - base) / 2;
    }

    fn lines(self: Cell, sink: anytype, a: [4]u8) void {
        // 横は (左, 右) と (上, 下)、縦はその逆。同じ計算を軸を入れ替えて使う
        self.axis(sink, true, a[0], a[1], a[2], a[3]);
        self.axis(sink, false, a[2], a[3], a[0], a[1]);
    }

    /// before と after はこの軸の線、near と far は交わる軸の線（near は上か左）
    fn axis(self: Cell, sink: anytype, horizontal: bool, before: u8, after: u8, near: u8, far: u8) void {
        const start = if (horizontal) self.x else self.y;
        const length = if (horizontal) self.w else self.h;
        const cross0 = if (horizontal) self.y else self.x;
        const cross_len = if (horizontal) self.h else self.w;
        const t = self.t;
        const mid = center(start, length, t, t); // 交わる細い線の始まり
        const cross_mid = center(cross0, cross_len, t, t);

        for ([_]u8{ before, after }, 0..) |kind, side| {
            if (kind == 0) continue;
            const is_after = side == 1;
            if (kind == 3) {
                // 2本それぞれが、交わる線のどこで止まるか
                for ([_]f32{ -t, t }, [_]u8{ near, far }, [_]u8{ far, near }) |offset, adjacent, opposite| {
                    const reach: f32 = if (adjacent == 3) t else if (adjacent == 0 and opposite == 3) -t else 0;
                    const edge = mid + if (is_after) reach else t - reach;
                    self.bar(sink, horizontal, start, length, is_after, edge, cross_mid + offset, t);
                }
                continue;
            }
            const thick = self.thickness(kind);
            const edge = if (near == 3 or far == 3) edge: {
                const other = if (is_after) before else after;
                // 二重線を貫くか角になるなら遠いほうまで、横から付くだけなら近いほうまで
                const reach: f32 = if (near == 3 and far == 3 and other == 0) t else -t;
                break :edge mid + if (is_after) reach else t - reach;
            } else edge: {
                const cross = @max(if (near == 0) 0 else self.thickness(near), if (far == 0) 0 else self.thickness(far), t);
                const cross_start = mid - (cross - t) / 2;
                break :edge if (is_after) cross_start else cross_start + cross;
            };
            self.bar(sink, horizontal, start, length, is_after, edge, cross_mid - (thick - t) / 2, thick);
        }
    }

    fn bar(_: Cell, sink: anytype, horizontal: bool, start: f32, length: f32, is_after: bool, edge: f32, cross: f32, thick: f32) void {
        const a = if (is_after) edge else start;
        const b = if (is_after) start + length else edge;
        if (horizontal) sink.rect(a, cross, b, cross + thick, 1) else sink.rect(cross, a, cross + thick, b, 1);
    }

    fn dashes(self: Cell, sink: anytype, count: u8, horizontal: bool, heavy: bool) void {
        const thick = if (heavy) self.heavy else self.t;
        const length = if (horizontal) self.w else self.h;
        const n: f32 = @floatFromInt(count);
        const gap = @max(1, @round(length / n / 3));
        for (0..count) |i| {
            const k: f32 = @floatFromInt(i);
            const a = @round(length * k / n);
            const b = @max(a + 1, @round(length * (k + 1) / n) - gap);
            if (horizontal) {
                const y0 = center(self.y, self.h, self.t, thick);
                sink.rect(self.x + a, y0, self.x + b, y0 + thick, 1);
            } else {
                const x0 = center(self.x, self.w, self.t, thick);
                sink.rect(x0, self.y + a, x0 + thick, self.y + b, 1);
            }
        }
    }

    /// 丸い角。dx が 1 なら右へ、dy が 1 なら下へ伸びる
    fn arc(self: Cell, sink: anytype, dx: f32, dy: f32) void {
        const t = self.t;
        // 直線の部分とつながるように、線の中心を通す
        const cx = center(self.x, self.w, t, t) + t / 2;
        const cy = center(self.y, self.h, t, t) + t / 2;
        const right = if (dx > 0) self.x + self.w - cx else cx - self.x;
        const down = if (dy > 0) self.y + self.h - cy else cy - self.y;
        const r = @min(right, down);
        const ox = cx + dx * r;
        const oy = cy + dy * r;
        var py = self.y;
        while (py < self.y + self.h) : (py += 1) {
            var px = self.x;
            while (px < self.x + self.w) : (px += 1) {
                const mx = px + 0.5;
                const my = py + 0.5;
                // 角の側だけが曲線。残りは直線
                const in_x = (ox - mx) * dx > 0;
                const in_y = (oy - my) * dy > 0;
                const distance = if (in_x and in_y)
                    @abs(@sqrt((mx - ox) * (mx - ox) + (my - oy) * (my - oy)) - r)
                else if (in_x) @abs(mx - cx) else if (in_y) @abs(my - cy) else continue;
                dot(sink, px, py, t / 2 + 0.5 - distance);
            }
        }
    }

    fn diagonal(self: Cell, sink: anytype, rising: bool) void {
        const norm = @sqrt(self.w * self.w + self.h * self.h);
        var py: f32 = 0;
        while (py < self.h) : (py += 1) {
            var px: f32 = 0;
            while (px < self.w) : (px += 1) {
                const mx = if (rising) self.w - px - 0.5 else px + 0.5;
                const distance = @abs(mx * self.h - (py + 0.5) * self.w) / norm;
                dot(sink, self.x + px, self.y + py, self.t / 2 + 0.5 - distance);
            }
        }
    }

    const Shape = enum {
        arrow,
        round,
        /// 下の辺、上の辺が広い直角三角
        lower,
        upper,

        /// 上から v の所での、根元の辺からの幅。どちらも 0 から 1
        fn extent(self: Shape, v: f32) f32 {
            const u = @abs(2 * v - 1);
            return switch (self) {
                .arrow => 1 - u,
                .round => @sqrt(@max(0, 1 - u * u)),
                .lower => v,
                .upper => 1 - v,
            };
        }
    };

    /// 左の辺を根元にして塗る。flip なら右の辺
    fn fill(self: Cell, sink: anytype, shape: Shape, flip: bool) void {
        var py: f32 = 0;
        while (py < self.h) : (py += 1) {
            // 丸の上下は1行で幅が大きく変わるので、行を分けて平均する
            var extents: [4]f32 = undefined;
            for (&extents, 0..) |*e, i| {
                e.* = self.w * shape.extent((py + (@as(f32, @floatFromInt(i)) + 0.5) / 4) / self.h);
            }
            const full = @floor(std.mem.min(f32, &extents));
            const y = self.y + py;
            const x0 = if (flip) self.x + self.w - full else self.x;
            if (full > 0) sink.rect(x0, y, x0 + full, y + 1, 1);
            var px = full;
            while (px < self.w) : (px += 1) {
                var alpha: f32 = 0;
                for (extents) |e| alpha += std.math.clamp(e - px, 0, 1) / 4;
                dot(sink, if (flip) self.x + self.w - px - 1 else self.x + px, y, alpha);
            }
        }
    }

    /// 半円の縁だけ
    fn bow(self: Cell, sink: anytype, flip: bool) void {
        // 線の太さが切れないように、少し内側に描く
        const a = self.w - self.t / 2;
        const b = (self.h - self.t) / 2;
        var py: f32 = 0;
        while (py < self.h) : (py += 1) {
            const my = (py + 0.5 - self.h / 2) / b;
            var px: f32 = 0;
            while (px < self.w) : (px += 1) {
                const mx = (if (flip) self.w - px - 0.5 else px + 0.5) / a;
                // 楕円までの距離の近似
                const q = @sqrt(mx * mx + my * my);
                const slope = @sqrt(mx * mx / (a * a) + my * my / (b * b));
                if (slope == 0) continue;
                dot(sink, self.x + px, self.y + py, self.t / 2 + 0.5 - @abs(q - 1) * q / slope);
            }
        }
    }

    /// 三角の縁だけ
    fn chevron(self: Cell, sink: anytype, flip: bool) void {
        const half = self.h / 2;
        // 線の太さで先端が切れないように、少し内側に描く
        const w = self.w - self.t;
        const norm = @sqrt(w * w + half * half);
        var py: f32 = 0;
        while (py < self.h) : (py += 1) {
            const from_middle = @abs(py + 0.5 - half);
            var px: f32 = 0;
            while (px < self.w) : (px += 1) {
                const mx = if (flip) self.w - px - 0.5 else px + 0.5;
                const distance = @abs(mx * half - (half - from_middle) * w) / norm;
                dot(sink, self.x + px, self.y + py, self.t / 2 + 0.5 - distance);
            }
        }
    }

    fn dot(sink: anytype, x: f32, y: f32, alpha: f32) void {
        if (alpha > 0.02) sink.rect(x, y, x + 1, y + 1, @min(alpha, 1));
    }

    fn block(self: Cell, sink: anytype, c: u21) void {
        const x0 = self.x;
        const y0 = self.y;
        const x1 = x0 + self.w;
        const y1 = y0 + self.h;
        const n: f32 = @floatFromInt(c & 0xF);
        switch (c) {
            0x2580 => sink.rect(x0, y0, x1, y1 - @round(self.h / 2), 1),
            0x2581...0x2588 => sink.rect(x0, y1 - @round(self.h * n / 8), x1, y1, 1),
            0x2589...0x258F => sink.rect(x0, y0, x0 + @max(1, @round(self.w * (16 - n) / 8)), y1, 1),
            0x2590 => sink.rect(x0 + @round(self.w / 2), y0, x1, y1, 1),
            0x2591...0x2593 => sink.rect(x0, y0, x1, y1, n * 0.25),
            0x2594 => sink.rect(x0, y0, x1, y0 + @max(1, @round(self.h / 8)), 1),
            0x2595 => sink.rect(x1 - @max(1, @round(self.w / 8)), y0, x1, y1, 1),
            else => {
                // 左上 1、右上 2、左下 4、右下 8
                const bits = [_]u4{ 4, 8, 1, 13, 9, 7, 11, 2, 6, 14 };
                const b = bits[c - 0x2596];
                const mx = x0 + @round(self.w / 2);
                const my = y1 - @round(self.h / 2);
                if (b & 1 != 0) sink.rect(x0, y0, mx, my, 1);
                if (b & 2 != 0) sink.rect(mx, y0, x1, my, 1);
                if (b & 4 != 0) sink.rect(x0, my, mx, y1, 1);
                if (b & 8 != 0) sink.rect(mx, my, x1, y1, 1);
            },
        }
    }
};

const testing = std.testing;

/// 塗った画素を記録する
const Canvas = struct {
    const w = 11;
    const h = 22;
    on: [h][w]bool = @splat(@splat(false)),
    outside: bool = false,

    fn rect(self: *Canvas, x0: f32, y0: f32, x1: f32, y1: f32, alpha: f32) void {
        if (x0 < 0 or y0 < 0 or x1 > w or y1 > h or x0 >= x1 or y0 >= y1 or alpha <= 0 or alpha > 1) self.outside = true;
        for (&self.on, 0..) |*row, y| for (row, 0..) |*p, x| {
            const fx: f32 = @floatFromInt(x);
            const fy: f32 = @floatFromInt(y);
            if (alpha > 0.3 and fx >= x0 and fx < x1 and fy >= y0 and fy < y1) p.* = true;
        };
    }

    fn of(c: u21) Canvas {
        var self: Canvas = .{};
        draw(c, 0, 0, w, h, &self);
        return self;
    }

    /// 左、右、上、下の端に触れている画素の数
    fn edges(self: *const Canvas) [4]usize {
        var n: [4]usize = @splat(0);
        for (self.on) |row| {
            n[0] += @intFromBool(row[0]);
            n[1] += @intFromBool(row[w - 1]);
        }
        for (self.on[0], self.on[h - 1]) |a, b| {
            n[2] += @intFromBool(a);
            n[3] += @intFromBool(b);
        }
        return n;
    }

    /// つながった塊の数
    fn pieces(self: *const Canvas) usize {
        var seen = self.on;
        var count: usize = 0;
        for (0..h) |y| for (0..w) |x| if (seen[y][x]) {
            count += 1;
            var stack: [w * h][2]usize = undefined;
            var len: usize = 1;
            stack[0] = .{ x, y };
            seen[y][x] = false;
            while (len > 0) {
                len -= 1;
                const px, const py = stack[len];
                for ([_][2]i32{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 } }) |d| {
                    const nx = @as(i32, @intCast(px)) + d[0];
                    const ny = @as(i32, @intCast(py)) + d[1];
                    if (nx < 0 or ny < 0 or nx >= w or ny >= h or !seen[@intCast(ny)][@intCast(nx)]) continue;
                    seen[@intCast(ny)][@intCast(nx)] = false;
                    stack[len] = .{ @intCast(nx), @intCast(ny) };
                    len += 1;
                }
            }
        };
        return count;
    }
};

test "線は、表のとおりの端に、決まった太さで届く" {
    for (arms, 0..) |a, i| {
        if (std.mem.eql(u8, &a, &.{ 0, 0, 0, 0 })) continue;
        const canvas: Canvas = .of(@intCast(0x2500 + i));
        try testing.expect(!canvas.outside);
        for (canvas.edges(), a) |n, kind| {
            // 二重線は、細い線2本
            const expected: usize = switch (kind) {
                0 => 0,
                1 => 1,
                2 => 3,
                else => 2,
            };
            try testing.expectEqual(expected, n);
        }
    }
}

test "線が途切れない" {
    const Case = struct { u21, usize };
    for ([_]Case{
        .{ '┼', 1 },
        .{ '╋', 1 },
        .{ '┏', 1 },
        .{ '┡', 1 },
        .{ '╽', 1 },
        .{ '═', 2 },
        .{ '╔', 2 },
        .{ '╬', 4 },
        .{ '╠', 3 },
        .{ '╦', 3 },
        .{ '╪', 1 },
        .{ '╫', 1 },
        .{ '╞', 1 },
        .{ '╟', 2 },
        .{ '╒', 1 },
        .{ '╓', 1 },
        .{ '╤', 2 },
        .{ '╥', 1 },
        .{ '╛', 1 },
        .{ '╜', 1 },
        .{ '╭', 1 },
        .{ '╯', 1 },
        .{ '┄', 3 },
        .{ '┋', 4 },
        .{ '╎', 2 },
    }) |c| {
        const canvas: Canvas = .of(c[0]);
        testing.expectEqual(c[1], canvas.pieces()) catch |err| {
            std.debug.print("U+{X}\n", .{c[0]});
            return err;
        };
    }
}

test "どの大きさでも、セルからはみ出さない" {
    const Sink = struct {
        w: f32,
        h: f32,
        ok: bool = true,
        fn rect(self: *@This(), x0: f32, y0: f32, x1: f32, y1: f32, alpha: f32) void {
            if (x0 < 5 or y0 < 7 or x1 > 5 + self.w or y1 > 7 + self.h or alpha <= 0 or alpha > 1) self.ok = false;
        }
    };
    for ([_][2]f32{ .{ 6, 12 }, .{ 7, 15 }, .{ 11, 22 }, .{ 17, 34 }, .{ 40, 77 } }) |size| {
        var c: u21 = 0x2500;
        while (c <= 0xE0BF) : (c = if (c == 0x259F) 0xE0B0 else c + 1) {
            var sink: Sink = .{ .w = size[0], .h = size[1] };
            draw(c, 5, 7, size[0], size[1], &sink);
            testing.expect(sink.ok) catch |err| {
                std.debug.print("U+{X} {d}x{d}\n", .{ c, size[0], size[1] });
                return err;
            };
        }
    }
}

test "矢印は、隣の色と隙間なくつながる" {
    // 塗りの根元は全部の行に届き、先端は反対の端の近くまで届く
    try testing.expectEqual(Canvas.h, Canvas.of(0xE0B0).edges()[0]);
    try testing.expectEqual(Canvas.h, Canvas.of(0xE0B2).edges()[1]);
    try testing.expect(Canvas.of(0xE0B0).on[Canvas.h / 2][Canvas.w - 2]);
    try testing.expectEqual(1, Canvas.of(0xE0B1).pieces());
    try testing.expectEqual(1, Canvas.of(0xE0B3).pieces());
}

test "半円と斜めの区切りは、隣の色と隙間なくつながる" {
    try testing.expect(Canvas.of(0xE0B4).edges()[0] >= Canvas.h - 2);
    try testing.expect(Canvas.of(0xE0B6).edges()[1] >= Canvas.h - 2);
    try testing.expect(Canvas.of(0xE0B4).on[Canvas.h / 2][Canvas.w - 1]);
    try testing.expect(Canvas.of(0xE0B6).on[Canvas.h / 2][0]);
    try testing.expectEqual(1, Canvas.of(0xE0B5).pieces());
    try testing.expectEqual(1, Canvas.of(0xE0B7).pieces());
    // 左下、右下、左上、右上。埋まる角と、空く角
    for ([_]u21{ 0xE0B8, 0xE0BA, 0xE0BC, 0xE0BE }, 0..) |c, i| {
        const on = Canvas.of(c).on;
        const x: usize = if (i & 1 == 0) 0 else Canvas.w - 1;
        const y: usize = if (i < 2) Canvas.h - 1 else 0;
        try testing.expect(on[y][x]);
        try testing.expect(!on[Canvas.h - 1 - y][Canvas.w - 1 - x]);
    }
}

test "丸い角は、隣の直線とつながる" {
    const h: Canvas = .of('─');
    const v: Canvas = .of('│');
    const arc: Canvas = .of('╭');
    for (0..Canvas.h) |y| try testing.expectEqual(h.on[y][0], arc.on[y][Canvas.w - 1]);
    for (0..Canvas.w) |x| try testing.expectEqual(v.on[0][x], arc.on[Canvas.h - 1][x]);
}
