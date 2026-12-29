//! アイコンを作る。猫耳の付いた端末。
//!
//!   icon <出力.svg> <出力.ico>    （zig build icon）
//!
//! 小さいと文字が潰れるので、24px までは `skk` の代わりに、変換の印の ▽ を鼻のように置く。

const std = @import("std");
const Allocator = std.mem.Allocator;

const Point = [2]f64;
/// 折れ線を `radius` だけ太らせたもの。`filled` なら内側も塗る。座標は 64x64
const Shape = struct { points: []const Point, radius: f64, filled: bool = true, color: [3]u8 };

const frame: [3]u8 = .{ 0xF2, 0x9F, 0x3D };
const inner: [3]u8 = .{ 0xFF, 0xD9, 0xB0 };
const screen: [3]u8 = .{ 0x1C, 0x1F, 0x2A };
const text: [3]u8 = .{ 0xF4, 0xF6, 0xFA };

const large = [_]Shape{
    .{ .points = &.{ .{ 7, 26 }, .{ 10, 5 }, .{ 28, 18 } }, .radius = 3, .color = frame },
    .{ .points = &.{ .{ 57, 26 }, .{ 54, 5 }, .{ 36, 18 } }, .radius = 3, .color = frame },
    .{ .points = &.{ .{ 12, 17 }, .{ 13, 10 }, .{ 20, 15 } }, .radius = 1.5, .color = inner },
    .{ .points = &.{ .{ 52, 17 }, .{ 51, 10 }, .{ 44, 15 } }, .radius = 1.5, .color = inner },
    .{ .points = &.{ .{ 10, 22 }, .{ 54, 22 }, .{ 54, 54 }, .{ 10, 54 } }, .radius = 8, .color = frame },
    .{ .points = &.{ .{ 10, 22 }, .{ 54, 22 }, .{ 54, 54 }, .{ 10, 54 } }, .radius = 4, .color = screen },
    // s
    .{ .points = &letter_s, .radius = 2, .filled = false, .color = text },
    // k k
    .{ .points = &.{ .{ 28, 27 }, .{ 28, 48 } }, .radius = 2, .filled = false, .color = text },
    .{ .points = &.{ .{ 36, 35 }, .{ 28, 42 } }, .radius = 2, .filled = false, .color = text },
    .{ .points = &.{ .{ 31, 40 }, .{ 36.5, 48 } }, .radius = 2, .filled = false, .color = text },
    .{ .points = &.{ .{ 43.5, 27 }, .{ 43.5, 48 } }, .radius = 2, .filled = false, .color = text },
    .{ .points = &.{ .{ 51.5, 35 }, .{ 43.5, 42 } }, .radius = 2, .filled = false, .color = text },
    .{ .points = &.{ .{ 46.5, 40 }, .{ 52, 48 } }, .radius = 2, .filled = false, .color = text },
};

/// 上の弧は左回り、下の弧は右回り
const letter_s = arc(.{ 16.4, 38.2 }, .{ 4, 3.2 }, -30, -270) ++ arc(.{ 16.4, 44.7 }, .{ 4.2, 3.3 }, -90, 150);

fn arc(center: Point, radius: Point, from: f64, to: f64) [13]Point {
    var out: [13]Point = undefined;
    for (&out, 0..) |*p, i| {
        const a = std.math.degreesToRadians(from + (to - from) * @as(f64, @floatFromInt(i)) / 12);
        // SVG に短く書けるように丸める
        p.* = .{ @round((center[0] + radius[0] * @cos(a)) * 100) / 100, @round((center[1] + radius[1] * @sin(a)) * 100) / 100 };
    }
    return out;
}

const small = [_]Shape{
    .{ .points = &.{ .{ 4, 30 }, .{ 6, 4 }, .{ 28, 20 } }, .radius = 3, .color = frame },
    .{ .points = &.{ .{ 60, 30 }, .{ 58, 4 }, .{ 36, 20 } }, .radius = 3, .color = frame },
    .{ .points = &.{ .{ 8, 24 }, .{ 56, 24 }, .{ 56, 56 }, .{ 8, 56 } }, .radius = 8, .color = frame },
    .{ .points = &.{ .{ 11, 27 }, .{ 53, 27 }, .{ 53, 53 }, .{ 11, 53 } }, .radius = 3, .color = screen },
    .{ .points = &.{ .{ 22, 34 }, .{ 42, 34 }, .{ 32, 46 } }, .radius = 2, .color = text },
};

const sizes = [_]u16{ 16, 20, 24, 32, 40, 48, 64, 256 };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) return error.Usage;
    const cwd = std.Io.Dir.cwd();
    try cwd.writeFile(init.io, .{ .sub_path = args[1], .data = try svg(arena, &large) });
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try ico(arena) });
}

fn svg(arena: Allocator, shapes: []const Shape) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 64 64\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\n");
    for (shapes) |shape| {
        const color = std.fmt.bytesToHex(shape.color, .lower);
        try w.writeAll("<path d=\"");
        for (shape.points, 0..) |p, i| try w.print("{s}{d} {d}", .{ if (i == 0) "M" else "L", p[0], p[1] });
        try w.print("{s}\" fill=\"{s}{s}\" stroke=\"#{s}\" stroke-width=\"{d}\"/>\n", .{
            if (shape.filled) "Z" else "",
            if (shape.filled) "#" else "none",
            if (shape.filled) &color else "",
            &color,
            shape.radius * 2,
        });
    }
    try w.writeAll("</svg>\n");
    return out.written();
}

/// 中身は PNG。Windows Vista 以降とブラウザが読める
fn ico(arena: Allocator) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    var images: [sizes.len][]const u8 = undefined;
    for (sizes, &images) |size, *image| image.* = try png(arena, size, try draw(arena, if (size <= 24) &small else &large, size));
    try w.writeInt(u16, 0, .little);
    try w.writeInt(u16, 1, .little);
    try w.writeInt(u16, sizes.len, .little);
    var offset: u32 = 6 + 16 * sizes.len;
    for (sizes, images) |size, image| {
        try w.writeAll(&.{ @truncate(size), @truncate(size), 0, 0 }); // 256 は 0 と書く
        try w.writeInt(u16, 1, .little);
        try w.writeInt(u16, 32, .little);
        try w.writeInt(u32, @intCast(image.len), .little);
        try w.writeInt(u32, offset, .little);
        offset += @intCast(image.len);
    }
    for (images) |image| try w.writeAll(image);
    return out.written();
}

/// RGBA。1画素を 8x8 に分けて数える
fn draw(arena: Allocator, shapes: []const Shape, size: u16) ![]const u8 {
    const n = 8;
    const out = try arena.alloc(u8, @as(usize, size) * size * 4);
    const scale = 64.0 / @as(f64, @floatFromInt(@as(u32, size) * n));
    for (0..size) |y| for (0..size) |x| {
        var sum: [3]u32 = @splat(0);
        var hits: u32 = 0;
        for (0..n) |j| for (0..n) |i| {
            const p: Point = .{
                (@as(f64, @floatFromInt(x * n + i)) + 0.5) * scale,
                (@as(f64, @floatFromInt(y * n + j)) + 0.5) * scale,
            };
            var k = shapes.len;
            while (k > 0) {
                k -= 1;
                if (!covers(shapes[k], p)) continue;
                for (&sum, shapes[k].color) |*s, c| s.* += c;
                hits += 1;
                break;
            }
        };
        const pixel = out[(y * size + x) * 4 ..][0..4];
        for (pixel[0..3], sum) |*d, s| d.* = if (hits == 0) 0 else @intCast((s + hits / 2) / hits);
        pixel[3] = @intCast((hits * 255 + n * n / 2) / (n * n));
    };
    return out;
}

fn covers(shape: Shape, p: Point) bool {
    const points = shape.points;
    var inside = false;
    for (points, 0..) |a, i| {
        if (i + 1 == points.len and !shape.filled) break;
        const b = points[(i + 1) % points.len];
        const d: Point = .{ b[0] - a[0], b[1] - a[1] };
        const length = @max(d[0] * d[0] + d[1] * d[1], 1e-9);
        const t = std.math.clamp(((p[0] - a[0]) * d[0] + (p[1] - a[1]) * d[1]) / length, 0, 1);
        if (std.math.hypot(p[0] - a[0] - t * d[0], p[1] - a[1] - t * d[1]) <= shape.radius) return true;
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < a[0] + (p[1] - a[1]) / d[1] * d[0]) inside = !inside;
    }
    return shape.filled and inside;
}

fn png(arena: Allocator, size: u16, rgba: []const u8) ![]const u8 {
    var data: std.Io.Writer.Allocating = try .initCapacity(arena, 4096);
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var z: std.compress.flate.Compress = try .init(&data.writer, window, .zlib, .best);
    const stride = @as(usize, size) * 4;
    for (0..size) |y| {
        try z.writer.writeByte(0);
        try z.writer.writeAll(rgba[y * stride ..][0..stride]);
    }
    try z.finish();

    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll("\x89PNG\r\n\x1a\n");
    var head: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, 6, 0, 0, 0 };
    std.mem.writeInt(u32, head[0..4], size, .big);
    std.mem.writeInt(u32, head[4..8], size, .big);
    try chunk(w, "IHDR", &head);
    try chunk(w, "IDAT", data.written());
    try chunk(w, "IEND", "");
    return out.written();
}

fn chunk(w: *std.Io.Writer, name: *const [4]u8, data: []const u8) !void {
    try w.writeInt(u32, @intCast(data.len), .big);
    try w.writeAll(name);
    try w.writeAll(data);
    var crc: std.hash.Crc32 = .init();
    crc.update(name);
    crc.update(data);
    try w.writeInt(u32, crc.final(), .big);
}
