//! 絵を PNG で持つ絵文字フォント（OpenType の CBLC と CBDT）を読む。公開されている仕様から書いた。
//! Linux でよく使われる Noto Color Emoji がこの形で、輪郭を持たないので stb_truetype では読めない。

const std = @import("std");
const Allocator = std.mem.Allocator;
const font_file = @import("font_file.zig");
const png = @import("../gfx/png.zig");
const int = font_file.int;

/// 描く大きさに縮めた絵。位置は、文字の基準線の左端からの画素数で、下が正
pub const Bitmap = extern struct {
    pixels: [*]u8,
    width: u32,
    height: u32,
    x: i32,
    y: i32,
};

/// 1辺の上限。フォントが持つ絵にも、作る絵にも使う
const max_side = 1024;

pub const Bitmaps = struct {
    cblc: []const u8,
    cbdt: []const u8,
    /// 文字と字形の対応（形式12）の、見出しの後ろ
    groups: []const u8,
    /// どれも em に対する割合。descent は負
    ascent: f32,
    descent: f32,

    /// 絵を持たないフォントなら null
    pub fn open(data: []const u8, index: u32) ?Bitmaps {
        const head = font_file.tableOf(data, index, "head") orelse return null;
        const hhea = font_file.tableOf(data, index, "hhea") orelse return null;
        const em: f32 = @floatFromInt(int(u16, head, 18) orelse return null);
        const ascent: f32 = @floatFromInt(int(i16, hhea, 4) orelse return null);
        const descent: f32 = @floatFromInt(int(i16, hhea, 6) orelse return null);
        if (em == 0 or ascent - descent <= 0) return null;
        return .{
            .cblc = font_file.tableOf(data, index, "CBLC") orelse return null,
            .cbdt = font_file.tableOf(data, index, "CBDT") orelse return null,
            .groups = groupsOf(font_file.tableOf(data, index, "cmap") orelse return null) orelse return null,
            .ascent = ascent / em,
            .descent = descent / em,
        };
    }

    fn groupsOf(cmap: []const u8) ?[]const u8 {
        for (0..int(u16, cmap, 2) orelse return null) |i| {
            const at: usize = int(u32, cmap, 4 + 8 * i + 4) orelse return null;
            if ((int(u16, cmap, at) orelse continue) != 12) continue;
            const count: usize = int(u32, cmap, at + 12) orelse return null;
            if (count > (cmap.len - at - 16) / 12) return null;
            return cmap[at + 16 ..][0 .. count * 12];
        }
        return null;
    }

    /// 絵のない文字は 0
    pub fn glyph(self: Bitmaps, char: u32) u32 {
        var i: usize = 0;
        while (i < self.groups.len) : (i += 12) {
            if (char > int(u32, self.groups, i + 4).?) continue;
            const first = int(u32, self.groups, i).?;
            if (char < first) return 0;
            const found = int(u32, self.groups, i + 8).? +| (char - first);
            return if (self.locate(found) != null) found else 0;
        }
        return 0;
    }

    const Found = struct { data: []const u8, format: u16, ppem: u8 };

    /// 一番大きい絵の組から探す
    fn locate(self: Bitmaps, id: u32) ?Found {
        var best: ?usize = null;
        for (0..int(u32, self.cblc, 4) orelse return null) |i| {
            const ppem = int(u8, self.cblc, 8 + 48 * i + 45) orelse break;
            if (ppem > 0 and (best == null or ppem > self.cblc[best.? + 45])) best = 8 + 48 * i;
        }
        const size = best orelse return null;
        const array: usize = int(u32, self.cblc, size) orelse return null;
        for (0..int(u32, self.cblc, size + 8) orelse return null) |i| {
            const first = int(u16, self.cblc, array + 8 * i) orelse return null;
            const last = int(u16, self.cblc, array + 8 * i + 2) orelse return null;
            if (id < first or id > last) continue;
            const table = array + (int(u32, self.cblc, array + 8 * i + 4) orelse return null);
            const n = id - first;
            // 位置を4バイトか2バイトで並べたものだけを扱う
            const from: usize, const to: usize = switch (int(u16, self.cblc, table) orelse return null) {
                1 => .{
                    int(u32, self.cblc, table + 8 + 4 * n) orelse return null,
                    int(u32, self.cblc, table + 12 + 4 * n) orelse return null,
                },
                3 => .{
                    2 * @as(usize, int(u16, self.cblc, table + 8 + 2 * n) orelse return null),
                    2 * @as(usize, int(u16, self.cblc, table + 10 + 2 * n) orelse return null),
                },
                else => return null,
            };
            const start = @as(usize, int(u32, self.cblc, table + 4) orelse return null);
            if (from >= to or start + to > self.cbdt.len) return null;
            return .{
                .data = self.cbdt[start + from .. start + to],
                .format = int(u16, self.cblc, table + 2) orelse return null,
                .ppem = self.cblc[size + 45],
            };
        }
        return null;
    }

    /// 字幅。em に対する割合
    pub fn advance(self: Bitmaps, id: u32) f32 {
        const found = self.locate(id) orelse return 0;
        const width: f32 = @floatFromInt(int(u8, found.data, 4) orelse return 0);
        return width / @as(f32, @floatFromInt(found.ppem));
    }

    /// em は画素数。pixels は呼び出し側が解放する
    pub fn load(self: Bitmaps, gpa: Allocator, id: u32, em: f32) ?Bitmap {
        const found = self.locate(id) orelse return null;
        // 寸法の書き方が、小さいもの（5バイト）と大きいもの（8バイト）の2通りある
        const header: usize = switch (found.format) {
            17 => 5,
            18 => 8,
            else => return null,
        };
        const len = int(u32, found.data, header) orelse return null;
        if (len > found.data.len - header - 4) return null;
        const image = png.decode(gpa, found.data[header + 4 ..][0..len], .{ .side = max_side }) catch return null;
        defer gpa.free(image.pixels);
        const scale = em / @as(f32, @floatFromInt(found.ppem));
        const width = scaled(image.width, scale) orelse return null;
        const height = scaled(image.height, scale) orelse return null;
        const left: f32 = @floatFromInt(@as(i8, @bitCast(found.data[2])));
        const top: f32 = @floatFromInt(@as(i8, @bitCast(found.data[3])));
        return .{
            .pixels = (shrink(gpa, image, width, height) catch return null).ptr,
            .width = width,
            .height = height,
            .x = @intFromFloat(@round(left * scale)),
            .y = @intFromFloat(@round(-top * scale)),
        };
    }

    fn scaled(side: u32, scale: f32) ?u32 {
        const value = @round(@as(f32, @floatFromInt(side)) * scale);
        return if (value <= max_side) @max(1, @as(u32, @intFromFloat(value))) else null;
    }
};

/// em に対する、行の高さの割合。絵を持たないフォントなら null
pub fn heightPerEm(data: []const u8, index: u32) ?f32 {
    const b = Bitmaps.open(data, index) orelse return null;
    return b.ascent - b.descent;
}

/// 重なる画素を、面積に応じて平均する。透明な所の色が混ざらないよう、濃さを掛けて足す
fn shrink(gpa: Allocator, image: png.Image, width: u32, height: u32) Allocator.Error![]u8 {
    const out = try gpa.alloc(u8, @as(usize, width) * height * 4);
    const sx = @as(f32, @floatFromInt(image.width)) / @as(f32, @floatFromInt(width));
    const sy = @as(f32, @floatFromInt(image.height)) / @as(f32, @floatFromInt(height));
    for (0..height) |y| for (0..width) |x| {
        const rows: Span = .init(y, sy, image.height);
        const cols: Span = .init(x, sx, image.width);
        var sum: @Vector(4, f32) = @splat(0);
        var total: f32 = 0;
        for (rows.first..rows.end) |row| for (cols.first..cols.end) |col| {
            const weight = rows.weight(row) * cols.weight(col);
            const p = image.pixels[(row * image.width + col) * 4 ..][0..4];
            const alpha: f32 = @floatFromInt(p[3]);
            sum += @Vector(4, f32){ @floatFromInt(p[0]), @floatFromInt(p[1]), @floatFromInt(p[2]), 1 } * @as(@Vector(4, f32), @splat(alpha * weight));
            total += weight;
        };
        const to = out[(y * width + x) * 4 ..][0..4];
        to.* = @splat(0);
        if (sum[3] > 0) {
            for (to[0..3], 0..) |*c, i| c.* = byte(@as([4]f32, sum)[i] / sum[3]);
            to[3] = byte(sum[3] / total);
        }
    };
    return out;
}

fn byte(value: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 255)));
}

/// 縮めた後の1画素が覆う、元の画素の範囲
const Span = struct {
    from: f32,
    to: f32,
    first: usize,
    end: usize,

    fn init(i: usize, step: f32, limit: u32) Span {
        const from = @as(f32, @floatFromInt(i)) * step;
        const to = from + step;
        const first = @min(@as(usize, @intFromFloat(from)), limit - 1);
        return .{ .from = from, .to = to, .first = first, .end = std.math.clamp(@as(usize, @intFromFloat(@ceil(to))), first + 1, limit) };
    }

    fn weight(self: Span, i: usize) f32 {
        const at: f32 = @floatFromInt(i);
        return @max(1e-6, @min(self.to, at + 1) - @max(self.from, at));
    }
};

// ---- color_font.cpp から呼ばれる ----

const gpa_for_c = std.heap.smp_allocator;

pub fn bitmapGlyph(data: [*]const u8, size: usize, index: u32, char: u32) callconv(.c) u32 {
    return (Bitmaps.open(data[0..size], index) orelse return 0).glyph(char);
}

pub fn bitmapAdvance(data: [*]const u8, size: usize, index: u32, id: u32) callconv(.c) f32 {
    return (Bitmaps.open(data[0..size], index) orelse return 0).advance(id);
}

/// 絵を持たないフォントなら false
pub fn bitmapMetrics(data: [*]const u8, size: usize, index: u32, ascent: *f32, descent: *f32) callconv(.c) bool {
    const b = Bitmaps.open(data[0..size], index) orelse return false;
    ascent.* = b.ascent;
    descent.* = b.descent;
    return true;
}

pub fn bitmapLoad(data: [*]const u8, size: usize, index: u32, id: u32, em: f32, out: *Bitmap) callconv(.c) bool {
    const b = Bitmaps.open(data[0..size], index) orelse return false;
    out.* = b.load(gpa_for_c, id, em) orelse return false;
    return true;
}

pub fn bitmapFree(b: *const Bitmap) callconv(.c) void {
    gpa_for_c.free(b.pixels[0 .. @as(usize, b.width) * b.height * 4]);
}

const testing = std.testing;

/// 2x2 画素の絵を1つ持つフォント。ppem は 2、文字は U+1F600、字形は 7
fn sample(arena: Allocator) ![]u8 {
    const w = struct {
        fn n(list: *std.ArrayList(u8), a: Allocator, comptime T: type, v: T) !void {
            var buf: [@sizeOf(T)]u8 = undefined;
            std.mem.writeInt(T, &buf, v, .big);
            try list.appendSlice(a, &buf);
        }
        fn chunk(list: *std.ArrayList(u8), a: Allocator, kind: *const [4]u8, body: []const u8) !void {
            try n(list, a, u32, @intCast(body.len));
            const start = list.items.len;
            try list.appendSlice(a, kind);
            try list.appendSlice(a, body);
            try n(list, a, u32, std.hash.Crc32.hash(list.items[start..]));
        }
    };
    // 赤、透明な緑、赤、赤。圧縮なしの deflate
    const raw = [_]u8{ 0, 255, 0, 0, 255, 0, 255, 0, 0, 0, 255, 0, 0, 255, 255, 0, 0, 255 };
    var z: std.ArrayList(u8) = .empty;
    try z.appendSlice(arena, &.{ 0x78, 0x01, 1, raw.len, 0, 255 - raw.len, 255 });
    try z.appendSlice(arena, &raw);
    try w.n(&z, arena, u32, std.hash.Adler32.hash(&raw));
    var image: std.ArrayList(u8) = .empty;
    try image.appendSlice(arena, "\x89PNG\r\n\x1a\n");
    try w.chunk(&image, arena, "IHDR", &.{ 0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0 });
    try w.chunk(&image, arena, "IDAT", z.items);
    try w.chunk(&image, arena, "IEND", "");

    var cbdt: std.ArrayList(u8) = .empty;
    try cbdt.appendSlice(arena, &.{ 0, 3, 0, 0, 2, 2, 0, 2, 2 });
    try w.n(&cbdt, arena, u32, @intCast(image.items.len));
    try cbdt.appendSlice(arena, image.items);
    var cblc: std.ArrayList(u8) = .empty;
    try cblc.appendSlice(arena, &.{ 0, 3, 0, 0, 0, 0, 0, 1, 0, 0, 0, 56, 0, 0, 0, 24, 0, 0, 0, 1 });
    try cblc.appendSlice(arena, &@as([32]u8, @splat(0)));
    try cblc.appendSlice(arena, &.{ 2, 2, 32, 1 });
    try cblc.appendSlice(arena, &.{ 0, 7, 0, 7, 0, 0, 0, 8, 0, 1, 0, 17, 0, 0, 0, 4, 0, 0, 0, 0 });
    try w.n(&cblc, arena, u32, @intCast(cbdt.items.len - 4));
    const cmap = [_]u8{ 0, 0, 0, 1, 0, 3, 0, 10, 0, 0, 0, 12, 0, 12, 0, 0, 0, 0, 0, 28, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0xF6, 0, 0, 1, 0xF6, 1, 0, 0, 0, 7 };
    const head = @as([18]u8, @splat(0)) ++ [_]u8{ 0, 100 };
    const hhea = [_]u8{ 0, 0, 0, 0, 0, 90, 0xFF, 0xF6 };

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, &.{ 0, 1, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0 });
    var at: u32 = 12 + 16 * 5;
    const tables = [_]struct { *const [4]u8, []const u8 }{ .{ "CBDT", cbdt.items }, .{ "CBLC", cblc.items }, .{ "cmap", &cmap }, .{ "head", &head }, .{ "hhea", &hhea } };
    for (tables) |t| {
        try out.appendSlice(arena, t[0]);
        try w.n(&out, arena, u32, 0);
        try w.n(&out, arena, u32, at);
        try w.n(&out, arena, u32, @intCast(t[1].len));
        at += @intCast(t[1].len);
    }
    for (tables) |t| try out.appendSlice(arena, t[1]);
    return out.items;
}

test "絵を取り出して縮める" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = Bitmaps.open(try sample(a), 0).?;
    try testing.expectEqual(7, b.glyph(0x1F600));
    // 対応はあるが、絵がない
    try testing.expectEqual(0, b.glyph(0x1F601));
    try testing.expectEqual(0, b.glyph('a'));
    try testing.expectEqual(1, b.advance(7));
    const same = b.load(a, 7, 2).?;
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 255, 255, 0, 0, 255 }, same.pixels[0..16]);
    try testing.expectEqual(-2, same.y);
    // 透明な緑は混ざらない
    const small = b.load(a, 7, 1).?;
    try testing.expectEqual(1, small.width);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 191 }, small.pixels[0..4]);
    const large = b.load(a, 7, 5).?;
    try testing.expectEqual(5, large.height);
    try testing.expectEqual(null, b.load(a, 7, 1e9));
}

test "壊れたフォントで落ちない" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const good = try sample(arena.allocator());
    const data = try arena.allocator().dupe(u8, good);
    var random: std.Random.DefaultPrng = .init(5);
    const r = random.random();
    for (0..20000) |_| {
        @memcpy(data, good);
        for (0..r.intRangeAtMost(usize, 1, 3)) |_| data[r.uintLessThan(usize, data.len)] = r.int(u8);
        const b = Bitmaps.open(data[0..if (r.boolean()) data.len else r.uintAtMost(usize, data.len)], 0) orelse continue;
        _ = b.glyph(0x1F600);
        _ = b.advance(7);
        const image = b.load(testing.allocator, 7, 3) orelse continue;
        testing.allocator.free(image.pixels[0 .. @as(usize, image.width) * image.height * 4]);
    }
}
