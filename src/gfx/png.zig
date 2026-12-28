//! PNG を RGBA に展開する。W3C の PNG 仕様書から書いた。入力は信用しない。

const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

pub const Error = error{ BadPng, TooLarge, OutOfMemory };

pub const Image = struct {
    width: u32,
    height: u32,
    /// RGBA、1画素4バイト
    pixels: []u8,
};

pub const Limits = struct {
    side: u32 = 10_000,
    pixels: u64 = 40_000_000,
};

const signature = "\x89PNG\r\n\x1a\n";

const Kind = enum(u8) { gray = 0, rgb = 2, palette = 3, gray_alpha = 4, rgba = 6, _ };

const Header = struct {
    width: u32,
    height: u32,
    depth: u8,
    kind: Kind,
    interlaced: bool,

    fn channels(self: Header) u32 {
        return switch (self.kind) {
            .gray, .palette => 1,
            .gray_alpha => 2,
            .rgb => 3,
            .rgba => 4,
            _ => unreachable, // parse で弾いた
        };
    }

    fn rowBytes(self: Header, width: u32) usize {
        return @intCast((@as(u64, width) * self.channels() * self.depth + 7) / 8);
    }

    fn parse(d: []const u8, limits: Limits) Error!Header {
        if (d.len != 13) return error.BadPng;
        const h: Header = .{
            .width = std.mem.readInt(u32, d[0..4], .big),
            .height = std.mem.readInt(u32, d[4..8], .big),
            .depth = d[8],
            .kind = @fromBackingInt(d[9]),
            .interlaced = d[12] == 1,
        };
        const depth_ok = switch (h.kind) {
            .gray => h.depth == 1 or h.depth == 2 or h.depth == 4 or h.depth == 8 or h.depth == 16,
            .palette => h.depth == 1 or h.depth == 2 or h.depth == 4 or h.depth == 8,
            .rgb, .gray_alpha, .rgba => h.depth == 8 or h.depth == 16,
            _ => false,
        };
        if (!depth_ok or d[10] != 0 or d[11] != 0 or d[12] > 1) return error.BadPng;
        if (h.width == 0 or h.height == 0) return error.BadPng;
        if (h.width > limits.side or h.height > limits.side) return error.TooLarge;
        if (@as(u64, h.width) * h.height > limits.pixels) return error.TooLarge;
        return h;
    }
};

/// 行と列の始まりと間隔
const Pass = struct { x: u32, y: u32, dx: u32, dy: u32 };
const whole = [_]Pass{.{ .x = 0, .y = 0, .dx = 1, .dy = 1 }};
const adam7 = [_]Pass{
    .{ .x = 0, .y = 0, .dx = 8, .dy = 8 },
    .{ .x = 4, .y = 0, .dx = 8, .dy = 8 },
    .{ .x = 0, .y = 4, .dx = 4, .dy = 8 },
    .{ .x = 2, .y = 0, .dx = 4, .dy = 4 },
    .{ .x = 0, .y = 2, .dx = 2, .dy = 4 },
    .{ .x = 1, .y = 0, .dx = 2, .dy = 2 },
    .{ .x = 0, .y = 1, .dx = 1, .dy = 2 },
};

/// 結果の pixels は呼び出し側が解放する
pub fn decode(gpa: Allocator, source: []const u8, limits: Limits) Error!Image {
    if (!std.mem.startsWith(u8, source, signature)) return error.BadPng;
    var rest = source[signature.len..];
    var header: ?Header = null;
    var palette: [256][4]u8 = @splat(.{ 0, 0, 0, 255 });
    var palette_len: usize = 0;
    // 透明とみなす色。深さはそのまま
    var key: ?[3]u16 = null;
    var packed_data: std.ArrayList(u8) = .empty;
    defer packed_data.deinit(gpa);

    while (true) {
        if (rest.len < 12) return error.BadPng;
        const len = std.mem.readInt(u32, rest[0..4], .big);
        if (len > rest.len - 12) return error.BadPng;
        const name = rest[4..8];
        const data = rest[8..][0..len];
        if (std.hash.Crc32.hash(rest[4..][0 .. 4 + len]) != std.mem.readInt(u32, rest[8 + len ..][0..4], .big)) return error.BadPng;
        rest = rest[12 + len ..];

        if (header == null and !std.mem.eql(u8, name, "IHDR")) return error.BadPng;
        if (std.mem.eql(u8, name, "IHDR")) {
            if (header != null) return error.BadPng;
            header = try .parse(data, limits);
        } else if (std.mem.eql(u8, name, "PLTE")) {
            if (len == 0 or len % 3 != 0 or len > 768) return error.BadPng;
            palette_len = len / 3;
            for (0..palette_len) |i| palette[i][0..3].* = data[i * 3 ..][0..3].*;
        } else if (std.mem.eql(u8, name, "tRNS")) switch (header.?.kind) {
            .palette => for (data[0..@min(len, 256)], 0..) |a, i| {
                palette[i][3] = a;
            },
            .gray => {
                if (len != 2) return error.BadPng;
                key = @splat(std.mem.readInt(u16, data[0..2], .big));
            },
            .rgb => {
                if (len != 6) return error.BadPng;
                key = .{
                    std.mem.readInt(u16, data[0..2], .big),
                    std.mem.readInt(u16, data[2..4], .big),
                    std.mem.readInt(u16, data[4..6], .big),
                };
            },
            else => return error.BadPng,
        } else if (std.mem.eql(u8, name, "IDAT")) {
            try packed_data.appendSlice(gpa, data);
        } else if (std.mem.eql(u8, name, "IEND")) {
            break;
        } else if (name[0] & 0x20 == 0) return error.BadPng; // 知らないと表示できない種類
    }

    const h = header.?;
    if (h.kind == .palette and palette_len == 0) return error.BadPng;
    const pixels = try gpa.alloc(u8, @as(usize, h.width) * h.height * 4);
    errdefer gpa.free(pixels);

    const row_len = h.rowBytes(h.width);
    const buf = try gpa.alloc(u8, 2 * row_len + flate.max_window_len);
    defer gpa.free(buf);
    var row = buf[0..row_len];
    var previous = buf[row_len..][0..row_len];
    var input: std.Io.Reader = .fixed(packed_data.items);
    var inflate: flate.Decompress = .init(&input, .zlib, buf[2 * row_len ..]);

    const step = @max(1, h.channels() * h.depth / 8);
    for (if (h.interlaced) @as([]const Pass, &adam7) else &whole) |pass| {
        if (pass.x >= h.width or pass.y >= h.height) continue;
        const width = (h.width - pass.x + pass.dx - 1) / pass.dx;
        const n = h.rowBytes(width);
        @memset(previous, 0);
        var y = pass.y;
        while (y < h.height) : (y += pass.dy) {
            const filter = inflate.reader.takeByte() catch return error.BadPng;
            inflate.reader.readSliceAll(row[0..n]) catch return error.BadPng;
            try unfilter(filter, row[0..n], previous[0..n], step);
            for (0..width) |i| {
                const x = pass.x + i * pass.dx;
                pixels[(@as(usize, y) * h.width + x) * 4 ..][0..4].* =
                    pixel(h, row[0..n], i, &palette, palette_len, key) orelse return error.BadPng;
            }
            std.mem.swap([]u8, &row, &previous);
        }
    }
    return .{ .width = h.width, .height = h.height, .pixels = pixels };
}

fn unfilter(filter: u8, row: []u8, up: []const u8, step: usize) Error!void {
    switch (filter) {
        0 => {},
        1 => for (step..@max(step, row.len)) |i| {
            row[i] +%= row[i - step];
        },
        2 => for (row, up) |*b, u| {
            b.* +%= u;
        },
        3 => for (row, up, 0..) |*b, u, i| {
            const left: u16 = if (i >= step) row[i - step] else 0;
            b.* +%= @intCast((left + u) / 2);
        },
        4 => for (row, up, 0..) |*b, u, i| {
            const left: i16 = if (i >= step) row[i - step] else 0;
            const corner: i16 = if (i >= step) up[i - step] else 0;
            const p = left + u - corner;
            const da = @abs(p - left);
            const db = @abs(p - u);
            const dc = @abs(p - corner);
            b.* +%= if (da <= db and da <= dc) @intCast(left) else if (db <= dc) u else @intCast(corner);
        },
        else => return error.BadPng,
    }
}

/// index 番目の値。16 ビットまでそのまま
fn sample(h: Header, row: []const u8, index: usize) u16 {
    return switch (h.depth) {
        8 => row[index],
        16 => std.mem.readInt(u16, row[index * 2 ..][0..2], .big),
        else => {
            const bit = index * h.depth;
            const shift: u3 = @intCast(8 - h.depth - bit % 8);
            return (row[bit / 8] >> shift) & ((@as(u16, 1) << @intCast(h.depth)) - 1);
        },
    };
}

fn to8(h: Header, value: u16) u8 {
    return switch (h.depth) {
        8 => @intCast(value),
        16 => @intCast(value >> 8),
        else => @intCast(value * 255 / ((@as(u16, 1) << @intCast(h.depth)) - 1)),
    };
}

fn pixel(h: Header, row: []const u8, i: usize, palette: *const [256][4]u8, palette_len: usize, key: ?[3]u16) ?[4]u8 {
    switch (h.kind) {
        .palette => {
            const index = sample(h, row, i);
            return if (index < palette_len) palette[index] else null;
        },
        .gray => {
            const v = sample(h, row, i);
            const c = to8(h, v);
            return .{ c, c, c, if (key != null and key.?[0] == v) 0 else 255 };
        },
        .gray_alpha => {
            const c = to8(h, sample(h, row, i * 2));
            return .{ c, c, c, to8(h, sample(h, row, i * 2 + 1)) };
        },
        .rgb => {
            const v = [3]u16{ sample(h, row, i * 3), sample(h, row, i * 3 + 1), sample(h, row, i * 3 + 2) };
            const clear = if (key) |k| std.meta.eql(k, v) else false;
            return .{ to8(h, v[0]), to8(h, v[1]), to8(h, v[2]), if (clear) 0 else 255 };
        },
        .rgba => return .{
            to8(h, sample(h, row, i * 4)),
            to8(h, sample(h, row, i * 4 + 1)),
            to8(h, sample(h, row, i * 4 + 2)),
            to8(h, sample(h, row, i * 4 + 3)),
        },
        _ => unreachable,
    }
}

test "Paeth の同点では、左、上、左上の順に選ぶ" {
    // 左 11、上 8、左上 10 では、上と左上が同点になる
    var row = [_]u8{ 1, 0 };
    try unfilter(4, &row, &.{ 10, 8 }, 1);
    try std.testing.expectEqualSlices(u8, &.{ 11, 8 }, &row);
}
