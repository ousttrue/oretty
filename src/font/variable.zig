//! 可変フォントを、標準の太さ（400）の普通のフォントに作り替える。
//! ImGui の読み取り部は太さを指定できず、ファイルの既定の太さで描く。Noto Sans JP のように、
//! 既定が一番細いものがある。形式は OpenType の仕様（fvar、avar、gvar、glyf）による。

const std = @import("std");
const Allocator = std.mem.Allocator;
const font_file = @import("font_file.zig");
const int = font_file.int;
const tableOf = font_file.tableOf;

const regular_weight = 400;
const max_depth = 6;

/// 作り替えたファイルを返す。番号は 0 になる。要らないか、作り替えられなければ null
pub fn regular(gpa: Allocator, data: []const u8, index: u32) Allocator.Error!?[]u8 {
    const coords = (try coordinates(gpa, data, index)) orelse return null;
    defer gpa.free(coords);
    return build(gpa, data, index, coords) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Malformed => null,
    };
}

const Error = error{ OutOfMemory, Malformed };

/// 軸ごとの、-1 から 1 の位置。既定が標準の太さなら null
fn coordinates(gpa: Allocator, data: []const u8, index: u32) Allocator.Error!?[]f32 {
    const fvar = tableOf(data, index, "fvar") orelse return null;
    if (tableOf(data, index, "glyf") == null or tableOf(data, index, "gvar") == null) return null;
    const start: usize = int(u16, fvar, 4) orelse return null;
    const count = int(u16, fvar, 8) orelse return null;
    const size: usize = int(u16, fvar, 10) orelse return null;
    if (count == 0 or count > 64 or size < 20) return null;
    const out = try gpa.alloc(f32, count);
    @memset(out, 0);
    var changed = false;
    for (0..count) |axis| {
        const at = start + size * axis;
        if (int(u32, fvar, at) != std.mem.readInt(u32, "wght", .big)) continue;
        const low = fixed(fvar, at + 4) orelse break;
        const default = fixed(fvar, at + 8) orelse break;
        const high = fixed(fvar, at + 12) orelse break;
        if (!(low <= default and default <= high)) break;
        const want = std.math.clamp(regular_weight, low, high);
        if (want == default) break;
        const plain = if (want < default) (want - default) / (default - low) else (want - default) / (high - default);
        out[axis] = bend(tableOf(data, index, "avar"), axis, plain);
        changed = out[axis] != 0;
        break;
    }
    if (changed) return out;
    gpa.free(out);
    return null;
}

fn fixed(data: []const u8, at: usize) ?f32 {
    return @as(f32, @floatFromInt(int(i32, data, at) orelse return null)) / 65536;
}

fn f2dot14(data: []const u8, at: usize) ?f32 {
    return @as(f32, @floatFromInt(int(i16, data, at) orelse return null)) / 16384;
}

/// avar の折れ線で位置を直す
fn bend(avar: ?[]const u8, axis: usize, value: f32) f32 {
    const t = avar orelse return value;
    if (int(u16, t, 0) != 1) return value;
    var at: usize = 8;
    for (0..axis) |_| at += 2 + 4 * @as(usize, int(u16, t, at) orelse return value);
    const count = int(u16, t, at) orelse return value;
    var from: [2]f32 = .{ -1, -1 };
    for (0..count) |i| {
        const x = f2dot14(t, at + 2 + 4 * i) orelse return value;
        const y = f2dot14(t, at + 4 + 4 * i) orelse return value;
        if (value <= x) {
            if (i == 0 or x <= from[0]) return y;
            return from[1] + (y - from[1]) * (value - from[0]) / (x - from[0]);
        }
        from = .{ x, y };
    }
    return value;
}

/// 端を越えて読んだら error.Malformed
const Reader = struct {
    data: []const u8,
    at: usize = 0,

    fn get(self: *Reader, comptime T: type) error{Malformed}!T {
        const v = int(T, self.data, self.at) orelse return error.Malformed;
        self.at += @sizeOf(T);
        return v;
    }

    fn skip(self: *Reader, n: usize) error{Malformed}!void {
        if (n > self.data.len - self.at) return error.Malformed;
        self.at += n;
    }
};

const Point = struct { x: f32, y: f32, on: bool = false };
const Delta = struct { x: f32 = 0, y: f32 = 0 };
const Bounds = struct { x0: i16 = 0, y0: i16 = 0, x1: i16 = 0, y1: i16 = 0 };

fn build(gpa: Allocator, data: []const u8, index: u32, coords: []const f32) Error![]u8 {
    var b: Builder = .{
        .gpa = gpa,
        .glyf = tableOf(data, index, "glyf") orelse return error.Malformed,
        .loca = tableOf(data, index, "loca") orelse return error.Malformed,
        .long = (int(i16, tableOf(data, index, "head") orelse return error.Malformed, 50) orelse return error.Malformed) != 0,
        .count = int(u16, tableOf(data, index, "maxp") orelse return error.Malformed, 4) orelse return error.Malformed,
        .gvar = try .init(tableOf(data, index, "gvar") orelse return error.Malformed, coords),
    };
    defer b.deinit();
    try b.out.ensureTotalCapacity(gpa, b.glyf.len * 2);
    const metrics = int(u16, tableOf(data, index, "hhea") orelse return error.Malformed, 34) orelse return error.Malformed;
    const hmtx = try gpa.dupe(u8, tableOf(data, index, "hmtx") orelse return error.Malformed);
    defer gpa.free(hmtx);
    for (0..b.count) |id| {
        try b.offsets.append(gpa, @intCast(b.out.items.len));
        const wider = try b.convert(id);
        if (id < metrics) if (int(u16, hmtx, 4 * id)) |old| {
            std.mem.writeInt(u16, hmtx[4 * id ..][0..2], std.math.lossyCast(u16, @round(@as(f32, @floatFromInt(old)) + wider)), .big);
        };
        while (b.out.items.len % 4 != 0) try b.out.append(gpa, 0);
        if (b.out.items.len > std.math.maxInt(u32) / 2) return error.Malformed;
    }
    try b.offsets.append(gpa, @intCast(b.out.items.len));
    for (0..b.count) |id| {
        // 左の余白は、字形の左端と同じ
        const left = b.bounds(id, 0).x0;
        const at = if (id < metrics) 4 * id + 2 else 4 * @as(usize, metrics) + 2 * (id - metrics);
        if (at + 2 <= hmtx.len) std.mem.writeInt(i16, hmtx[at..][0..2], left, .big);
    }
    return b.file(data, index, hmtx);
}

const Builder = struct {
    gpa: Allocator,
    glyf: []const u8,
    loca: []const u8,
    long: bool,
    count: u16,
    gvar: Gvar,
    out: std.ArrayList(u8) = .empty,
    offsets: std.ArrayList(u32) = .empty,
    // 字形ごとに使い回す
    points: std.ArrayList(Point) = .empty,
    ends: std.ArrayList(u16) = .empty,
    sums: std.ArrayList(Delta) = .empty,

    fn deinit(self: *Builder) void {
        self.out.deinit(self.gpa);
        self.offsets.deinit(self.gpa);
        self.points.deinit(self.gpa);
        self.ends.deinit(self.gpa);
        self.sums.deinit(self.gpa);
        self.gvar.deinit(self.gpa);
    }

    fn source(self: *const Builder, id: usize) error{Malformed}![]const u8 {
        const from: usize, const to: usize = if (self.long) .{
            int(u32, self.loca, 4 * id) orelse return error.Malformed,
            int(u32, self.loca, 4 * id + 4) orelse return error.Malformed,
        } else .{
            @as(usize, int(u16, self.loca, 2 * id) orelse return error.Malformed) * 2,
            @as(usize, int(u16, self.loca, 2 * id + 2) orelse return error.Malformed) * 2,
        };
        if (from > to or to > self.glyf.len) return error.Malformed;
        return self.glyf[from..to];
    }

    /// 1字を足す。字幅の増えた量を返す
    fn convert(self: *Builder, id: usize) Error!f32 {
        const glyph = try self.source(id);
        self.points.clearRetainingCapacity();
        self.ends.clearRetainingCapacity();
        var r: Reader = .{ .data = glyph };
        const contours: i16 = if (glyph.len == 0) 0 else try r.get(i16);
        if (contours < 0) return self.convertComposite(id, glyph);
        if (contours > 0) try self.readSimple(&r, @intCast(contours));
        const n = self.points.items.len;
        try self.sumDeltas(id, n);
        const sums = self.sums.items;
        const shift = sums[n].x;
        if (n > 0) {
            for (self.points.items, sums[0..n]) |*p, d| {
                p.x = @round(p.x + d.x - shift);
                p.y = @round(p.y + d.y);
            }
            try self.writeSimple();
        }
        return sums[n + 1].x - shift;
    }

    fn readSimple(self: *Builder, r: *Reader, contours: usize) Error!void {
        try r.skip(8);
        var last: ?u16 = null;
        for (0..contours) |_| {
            const end = try r.get(u16);
            if (last) |l| if (end < l) return error.Malformed;
            last = end;
            try self.ends.append(self.gpa, end);
        }
        const n = @as(usize, last.?) + 1;
        if (n > r.data.len * 256) return error.Malformed;
        try r.skip(try r.get(u16)); // ヒント
        const flags = try self.gpa.alloc(u8, n);
        defer self.gpa.free(flags);
        var i: usize = 0;
        while (i < n) {
            const flag = try r.get(u8);
            const times: usize = if (flag & 8 != 0) @as(usize, try r.get(u8)) + 1 else 1;
            if (times > n - i) return error.Malformed;
            @memset(flags[i..][0..times], flag);
            i += times;
        }
        const points = try self.points.addManyAsSlice(self.gpa, n);
        var x: i32 = 0;
        for (points, flags) |*p, flag| {
            x += try coordinate(r, flag, 2, 16);
            p.* = .{ .x = @floatFromInt(x), .y = 0, .on = flag & 1 != 0 };
        }
        var y: i32 = 0;
        for (points, flags) |*p, flag| {
            y += try coordinate(r, flag, 4, 32);
            p.y = @floatFromInt(y);
        }
    }

    fn coordinate(r: *Reader, flag: u8, short: u8, same: u8) error{Malformed}!i32 {
        if (flag & short != 0) {
            const v: i32 = try r.get(u8);
            return if (flag & same != 0) v else -v;
        }
        return if (flag & same != 0) 0 else try r.get(i16);
    }

    fn put(self: *Builder, comptime T: type, value: T) Allocator.Error!void {
        std.mem.writeInt(T, try self.out.addManyAsArray(self.gpa, @sizeOf(T)), value, .big);
    }

    fn writeSimple(self: *Builder) Allocator.Error!void {
        var box: Bounds = .{ .x0 = 32767, .y0 = 32767, .x1 = -32768, .y1 = -32768 };
        for (self.points.items) |p| {
            const x = std.math.lossyCast(i16, p.x);
            const y = std.math.lossyCast(i16, p.y);
            box = .{ .x0 = @min(box.x0, x), .y0 = @min(box.y0, y), .x1 = @max(box.x1, x), .y1 = @max(box.y1, y) };
        }
        try self.put(i16, @intCast(self.ends.items.len));
        for ([_]i16{ box.x0, box.y0, box.x1, box.y1 }) |v| try self.put(i16, v);
        for (self.ends.items) |end| try self.put(u16, end);
        try self.put(u16, 0);
        const flags = self.out.items.len;
        for (self.points.items) |p| try self.out.append(self.gpa, @intFromBool(p.on));
        for ([_]struct { u8, u8 }{ .{ 2, 16 }, .{ 4, 32 } }, 0..) |bits, axis| {
            var last: i16 = 0;
            for (self.points.items, 0..) |p, i| {
                const v = std.math.lossyCast(i16, if (axis == 0) p.x else p.y);
                const d = @as(i32, v) - last;
                last = v;
                if (d == 0) {
                    self.out.items[flags + i] |= bits[1];
                } else if (@abs(d) < 256) {
                    self.out.items[flags + i] |= bits[0] | if (d > 0) bits[1] else 0;
                    try self.out.append(self.gpa, @intCast(@abs(d)));
                } else try self.put(i16, @truncate(d));
            }
        }
    }

    /// ほかの字形を組み合わせたもの。部品の位置だけが動く
    fn convertComposite(self: *Builder, id: usize, glyph: []const u8) Error!f32 {
        var n: usize = 0;
        var r: Reader = .{ .data = glyph, .at = 10 };
        while (true) : (n += 1) {
            const part = try Part.read(&r);
            if (!part.more()) break;
        }
        n += 1;
        try self.sumDeltas(id, n);
        const sums = self.sums.items;
        const shift = sums[n].x;
        try self.put(i16, -1);
        for (0..4) |_| try self.put(i16, 0); // 後で bounds が書く
        r.at = 10;
        for (sums[0..n]) |d| {
            const part = try Part.read(&r);
            // ヒントは持たない。位置は2バイトで書く
            try self.put(u16, part.flags & ~@as(u16, Part.instructions) | Part.words);
            try self.put(u16, part.glyph);
            if (part.flags & Part.offsets != 0) {
                try self.put(i16, std.math.lossyCast(i16, @round(@as(f32, @floatFromInt(part.x)) + d.x - shift)));
                try self.put(i16, std.math.lossyCast(i16, @round(@as(f32, @floatFromInt(part.y)) + d.y)));
            } else {
                try self.put(u16, @truncate(@as(u32, @bitCast(part.x))));
                try self.put(u16, @truncate(@as(u32, @bitCast(part.y))));
            }
            try self.out.appendSlice(self.gpa, part.scale);
        }
        return sums[n + 1].x - shift;
    }

    /// 作った字形の囲み。組み合わせたものは、部品から決めて書き込む（少し大きいことはある）
    fn bounds(self: *Builder, id: usize, depth: usize) Bounds {
        if (id >= self.count or depth > max_depth) return .{};
        const glyph = self.out.items[self.offsets.items[id]..self.offsets.items[id + 1]];
        if (glyph.len < 10) return .{};
        if (int(i16, glyph, 0).? >= 0) return .{
            .x0 = int(i16, glyph, 2).?,
            .y0 = int(i16, glyph, 4).?,
            .x1 = int(i16, glyph, 6).?,
            .y1 = int(i16, glyph, 8).?,
        };
        var box: ?[4]f32 = null;
        var r: Reader = .{ .data = glyph, .at = 10 };
        while (Part.read(&r) catch null) |part| {
            const m = part.matrix();
            const inner = self.bounds(part.glyph, depth + 1);
            const dx: f32, const dy: f32 = if (part.flags & Part.offsets != 0) .{ @floatFromInt(part.x), @floatFromInt(part.y) } else .{ 0, 0 };
            for ([_]i16{ inner.x0, inner.x1 }) |ix| for ([_]i16{ inner.y0, inner.y1 }) |iy| {
                const x = m[0] * @as(f32, @floatFromInt(ix)) + m[2] * @as(f32, @floatFromInt(iy)) + dx;
                const y = m[1] * @as(f32, @floatFromInt(ix)) + m[3] * @as(f32, @floatFromInt(iy)) + dy;
                box = if (box) |b| .{ @min(b[0], x), @min(b[1], y), @max(b[2], x), @max(b[3], y) } else .{ x, y, x, y };
            };
            if (!part.more()) break;
        }
        const b = box orelse return .{};
        const out: Bounds = .{
            .x0 = std.math.lossyCast(i16, @floor(b[0])),
            .y0 = std.math.lossyCast(i16, @floor(b[1])),
            .x1 = std.math.lossyCast(i16, @ceil(b[2])),
            .y1 = std.math.lossyCast(i16, @ceil(b[3])),
        };
        for ([_]i16{ out.x0, out.y0, out.x1, out.y1 }, 0..) |v, i| std.mem.writeInt(i16, glyph[2 + 2 * i ..][0..2], v, .big);
        return out;
    }

    /// n 個の点と、その後ろの字幅などを表す4点の、動く量を sums に入れる
    fn sumDeltas(self: *Builder, id: usize, n: usize) Error!void {
        self.sums.clearRetainingCapacity();
        try self.sums.appendNTimes(self.gpa, .{}, n + 4);
        try self.gvar.add(self.gpa, id, self.points.items, self.ends.items, self.sums.items);
    }

    fn file(self: *Builder, data: []const u8, index: u32, hmtx: []const u8) Error![]u8 {
        const loca = try self.gpa.alloc(u8, 4 * self.offsets.items.len);
        defer self.gpa.free(loca);
        for (self.offsets.items, 0..) |offset, i| std.mem.writeInt(u32, loca[4 * i ..][0..4], offset, .big);
        const head = try self.gpa.dupe(u8, tableOf(data, index, "head").?);
        defer self.gpa.free(head);
        std.mem.writeInt(i16, head[50..52], 1, .big);

        const Table = struct { tag: [4]u8, bytes: []const u8 };
        var tables: std.ArrayList(Table) = .empty;
        defer tables.deinit(self.gpa);
        // 読むのに使う表だけ。名前の順に並べる
        for ([_]*const [4]u8{ "OS/2", "cmap", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "name", "post" }) |tag| {
            const bytes = if (std.mem.eql(u8, tag, "glyf"))
                self.out.items
            else if (std.mem.eql(u8, tag, "loca"))
                loca
            else if (std.mem.eql(u8, tag, "head"))
                head
            else if (std.mem.eql(u8, tag, "hmtx"))
                hmtx
            else
                tableOf(data, index, tag) orelse continue;
            try tables.append(self.gpa, .{ .tag = tag.*, .bytes = bytes });
        }
        var total: usize = 12 + 16 * tables.items.len;
        for (tables.items) |t| total += std.mem.alignForward(usize, t.bytes.len, 4);
        const out = try self.gpa.alloc(u8, total);
        @memset(out, 0);
        std.mem.writeInt(u32, out[0..4], 0x00010000, .big);
        std.mem.writeInt(u16, out[4..6], @intCast(tables.items.len), .big);
        var at: usize = 12 + 16 * tables.items.len;
        for (tables.items, 0..) |t, i| {
            const entry = out[12 + 16 * i ..][0..16];
            entry[0..4].* = t.tag;
            std.mem.writeInt(u32, entry[8..12], @intCast(at), .big);
            std.mem.writeInt(u32, entry[12..16], @intCast(t.bytes.len), .big);
            @memcpy(out[at..][0..t.bytes.len], t.bytes);
            at += std.mem.alignForward(usize, t.bytes.len, 4);
        }
        return out;
    }
};

/// 組み合わせた字形の部品1つ
const Part = struct {
    flags: u16,
    glyph: u16,
    x: i32,
    y: i32,
    scale: []const u8,

    const words = 0x0001;
    const offsets = 0x0002;
    const instructions = 0x0100;

    fn more(self: Part) bool {
        return self.flags & 0x0020 != 0;
    }

    fn read(r: *Reader) error{Malformed}!Part {
        const flags = try r.get(u16);
        const glyph = try r.get(u16);
        const signed = flags & offsets != 0;
        var at: [2]i32 = undefined;
        for (&at) |*v| v.* = if (flags & words != 0)
            (if (signed) try r.get(i16) else try r.get(u16))
        else
            (if (signed) try r.get(i8) else try r.get(u8));
        const len: usize = if (flags & 0x0008 != 0) 2 else if (flags & 0x0040 != 0) 4 else if (flags & 0x0080 != 0) 8 else 0;
        const from = r.at;
        try r.skip(len);
        return .{ .flags = flags, .glyph = glyph, .x = at[0], .y = at[1], .scale = r.data[from..][0..len] };
    }

    fn matrix(self: Part) [4]f32 {
        var v: [4]f32 = undefined;
        for (0..self.scale.len / 2) |i| v[i] = f2dot14(self.scale, 2 * i).?;
        return switch (self.scale.len) {
            2 => .{ v[0], 0, 0, v[0] },
            4 => .{ v[0], 0, 0, v[1] },
            8 => v,
            else => .{ 1, 0, 0, 1 },
        };
    }
};

/// 字形ごとの、点の動き
const Gvar = struct {
    table: []const u8,
    coords: []const f32,
    shared: usize,
    shared_count: usize,
    count: usize,
    long: bool,
    base: usize,
    // 使い回す
    shared_points: std.ArrayList(u16) = .empty,
    own_points: std.ArrayList(u16) = .empty,
    xs: std.ArrayList(i16) = .empty,
    ys: std.ArrayList(i16) = .empty,
    moved: std.ArrayList(?Delta) = .empty,

    fn init(table: []const u8, coords: []const f32) error{Malformed}!Gvar {
        if (table.len < 20 or int(u16, table, 0).? != 1 or int(u16, table, 4).? != coords.len) return error.Malformed;
        return .{
            .table = table,
            .coords = coords,
            .shared_count = int(u16, table, 6).?,
            .shared = int(u32, table, 8).?,
            .count = int(u16, table, 12).?,
            .long = int(u16, table, 14).? & 1 != 0,
            .base = int(u32, table, 16).?,
        };
    }

    fn deinit(self: *Gvar, gpa: Allocator) void {
        self.shared_points.deinit(gpa);
        self.own_points.deinit(gpa);
        self.xs.deinit(gpa);
        self.ys.deinit(gpa);
        self.moved.deinit(gpa);
    }

    fn offset(self: *const Gvar, id: usize) error{Malformed}!usize {
        const v = if (self.long) int(u32, self.table, 20 + 4 * id) else if (int(u16, self.table, 20 + 2 * id)) |half| @as(u32, half) * 2 else null;
        return self.base + @as(usize, v orelse return error.Malformed);
    }

    /// points が空なら、組み合わせた字形か、何も描かない字形
    fn add(self: *Gvar, gpa: Allocator, id: usize, points: []const Point, ends: []const u16, sums: []Delta) Error!void {
        if (id >= self.count) return;
        const from = try self.offset(id);
        const to = try self.offset(id + 1);
        if (from == to) return;
        if (from > to or to > self.table.len) return error.Malformed;
        const data = self.table[from..to];
        var headers: Reader = .{ .data = data };
        const packed_count = try headers.get(u16);
        var body: Reader = .{ .data = data };
        try body.skip(try headers.get(u16));
        const has_shared = packed_count & 0x8000 != 0;
        var shared_all = true;
        if (has_shared) shared_all = try readPoints(gpa, &body, &self.shared_points, sums.len);
        for (0..packed_count & 0x0FFF) |_| {
            const size = try headers.get(u16);
            const tuple = try headers.get(u16);
            const scalar = try self.scalarOf(&headers, tuple);
            const start = body.at;
            try body.skip(size);
            if (scalar == 0) continue;
            var r: Reader = .{ .data = data[0..body.at], .at = start };
            const own = tuple & 0x2000 != 0;
            const all = if (own) try readPoints(gpa, &r, &self.own_points, sums.len) else shared_all;
            const chosen = if (own) self.own_points.items else self.shared_points.items;
            const n = if (all) sums.len else chosen.len;
            try readDeltas(gpa, &r, &self.xs, n);
            try readDeltas(gpa, &r, &self.ys, n);
            if (all) {
                for (sums, self.xs.items, self.ys.items) |*s, x, y| {
                    s.x += scalar * @as(f32, @floatFromInt(x));
                    s.y += scalar * @as(f32, @floatFromInt(y));
                }
                continue;
            }
            self.moved.clearRetainingCapacity();
            try self.moved.appendNTimes(gpa, null, sums.len);
            for (chosen, self.xs.items, self.ys.items) |i, x, y| {
                self.moved.items[i] = .{ .x = scalar * @as(f32, @floatFromInt(x)), .y = scalar * @as(f32, @floatFromInt(y)) };
            }
            var first: usize = 0;
            for (ends) |end| {
                const next = @as(usize, end) + 1;
                spread(points[first..next], self.moved.items[first..next]);
                first = next;
            }
            for (sums, self.moved.items) |*s, moved| if (moved) |d| {
                s.x += d.x;
                s.y += d.y;
            };
        }
    }

    /// 今の太さで、この動きをどれだけ使うか
    fn scalarOf(self: *const Gvar, headers: *Reader, tuple: u16) error{Malformed}!f32 {
        const size = 2 * self.coords.len;
        var peak: []const u8 = undefined;
        if (tuple & 0x8000 != 0) {
            peak = headers.data[headers.at..];
            try headers.skip(size);
        } else {
            const i = tuple & 0x0FFF;
            if (i >= self.shared_count or self.shared + size * (i + 1) > self.table.len) return error.Malformed;
            peak = self.table[self.shared + size * i ..];
        }
        const between: ?usize = if (tuple & 0x4000 != 0) headers.at else null;
        if (between != null) try headers.skip(2 * size);
        var scalar: f32 = 1;
        for (self.coords, 0..) |at, axis| {
            const top = f2dot14(peak, 2 * axis).?;
            if (top == 0 or at == top) continue;
            const low = if (between) |b| f2dot14(headers.data, b + 2 * axis).? else @min(0, top);
            const high = if (between) |b| f2dot14(headers.data, b + size + 2 * axis).? else @max(0, top);
            // 仕様で、無視することになっている範囲
            if (low > top or top > high or (low < 0 and high > 0)) continue;
            if (at <= low or at >= high) return 0;
            scalar *= if (at < top) (at - low) / (top - low) else (high - at) / (high - top);
        }
        return scalar;
    }
};

/// すべての点なら true
fn readPoints(gpa: Allocator, r: *Reader, out: *std.ArrayList(u16), limit: usize) Error!bool {
    out.clearRetainingCapacity();
    var count: usize = try r.get(u8);
    if (count == 0) return true;
    if (count & 0x80 != 0) count = (count & 0x7F) << 8 | try r.get(u8);
    var at: usize = 0;
    while (out.items.len < count) {
        const control = try r.get(u8);
        for (0..@as(usize, control & 0x7F) + 1) |_| {
            if (out.items.len == count) return error.Malformed;
            at += if (control & 0x80 != 0) try r.get(u16) else try r.get(u8);
            if (at >= limit) return error.Malformed;
            try out.append(gpa, @intCast(at));
        }
    }
    return false;
}

fn readDeltas(gpa: Allocator, r: *Reader, out: *std.ArrayList(i16), count: usize) Error!void {
    out.clearRetainingCapacity();
    while (out.items.len < count) {
        const control = try r.get(u8);
        const run = @as(usize, control & 0x3F) + 1;
        if (run > count - out.items.len) return error.Malformed;
        for (try out.addManyAsSlice(gpa, run)) |*v| v.* = switch (control >> 6) {
            0 => try r.get(i8),
            1 => try r.get(i16),
            2 => 0,
            else => return error.Malformed,
        };
    }
}

/// 1つの輪郭で、動きの書かれていない点を、前後の点から決める
fn spread(points: []const Point, moved: []?Delta) void {
    const first = for (moved, 0..) |m, i| {
        if (m != null) break i;
    } else return;
    var from = first;
    while (true) {
        var to = (from + 1) % points.len;
        while (moved[to] == null) to = (to + 1) % points.len;
        var i = (from + 1) % points.len;
        while (i != to) : (i = (i + 1) % points.len) {
            const a = moved[from].?;
            const b = moved[to].?;
            // 後で読む端は変えないので、埋めた点を書き込んでよい
            moved[i] = .{
                .x = interpolate(points[from].x, points[to].x, a.x, b.x, points[i].x),
                .y = interpolate(points[from].y, points[to].y, a.y, b.y, points[i].y),
            };
        }
        from = to;
        if (from == first) return;
    }
}

/// a と b の間なら比で、外なら近いほうに合わせる
fn interpolate(a: f32, b: f32, da: f32, db: f32, at: f32) f32 {
    if (a == b) return if (da == db) da else 0;
    const low, const d_low, const high, const d_high = if (a < b) .{ a, da, b, db } else .{ b, db, a, da };
    if (at <= low) return d_low;
    if (at >= high) return d_high;
    return d_low + (d_high - d_low) * (at - low) / (high - low);
}

const testing = std.testing;

test spread {
    const points = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 50, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 120, .y = 10 } };
    var moved = [_]?Delta{ .{ .x = 10, .y = 4 }, null, .{ .x = 30, .y = 4 }, null };
    spread(&points, &moved);
    try testing.expectEqual(Delta{ .x = 20, .y = 4 }, moved[1].?);
    try testing.expectEqual(Delta{ .x = 30, .y = 4 }, moved[3].?);
    // 1つだけなら、全部が同じだけ動く
    var one = [_]?Delta{ null, null, .{ .x = 7, .y = 1 }, null };
    spread(&points, &one);
    for (one) |d| try testing.expectEqual(Delta{ .x = 7, .y = 1 }, d.?);
    var nothing = [_]?Delta{ null, null, null, null };
    spread(&points, &nothing);
    try testing.expectEqual(null, nothing[0]);
}

test readPoints {
    var out: std.ArrayList(u16) = .empty;
    defer out.deinit(testing.allocator);
    var r: Reader = .{ .data = &.{ 4, 1, 2, 3, 0x81, 0, 5, 1, 0 } };
    try testing.expect(!try readPoints(testing.allocator, &r, &out, 1000));
    try testing.expectEqualSlices(u16, &.{ 2, 5, 10, 266 }, out.items);
    r = .{ .data = &.{0} };
    try testing.expect(try readPoints(testing.allocator, &r, &out, 1));
    r = .{ .data = &.{ 1, 0, 9 } };
    try testing.expectError(error.Malformed, readPoints(testing.allocator, &r, &out, 9));
}

test readDeltas {
    var out: std.ArrayList(i16) = .empty;
    defer out.deinit(testing.allocator);
    var r: Reader = .{ .data = &.{ 1, 5, 0xFF, 0x81, 0x40, 1, 0 } };
    try readDeltas(testing.allocator, &r, &out, 5);
    try testing.expectEqualSlices(i16, &.{ 5, -1, 0, 0, 256 }, out.items);
}

test bend {
    const avar = [_]u8{ 0, 1, 0, 0, 0, 0, 0, 1, 0, 4, 0xC0, 0, 0xC0, 0, 0, 0, 0, 0, 0x20, 0, 0x10, 0, 0x40, 0, 0x40, 0 };
    try testing.expectEqual(0.25, bend(&avar, 0, 0.5));
    try testing.expectEqual(0.125, bend(&avar, 0, 0.25));
    try testing.expectEqual(0.625, bend(&avar, 0, 0.75));
    try testing.expectEqual(-0.5, bend(&avar, 0, -0.5));
    try testing.expectEqual(0.3, bend(null, 0, 0.3));
}

/// 導入済みの可変フォント。なければ null
fn sample(a: Allocator) ?struct { []const u8, u32 } {
    const locate = if (@import("builtin").os.tag == .windows) @import("locate_windows.zig") else @import("locate_linux.zig");
    var env: std.process.Environ.Map = .init(a);
    for (locate.all(a, &env) catch return null) |font| {
        if (!std.mem.startsWith(u8, font.name, "Noto S")) continue;
        const data = std.Io.Dir.cwd().readFileAlloc(testing.io, font.path, a, .limited(64 << 20)) catch continue;
        if (coordinates(a, data, font.index) catch return null) |_| return .{ data, font.index };
    }
    return null;
}

test regular {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const data, const index = sample(arena.allocator()) orelse return error.SkipZigTest;
    const out = (try regular(testing.allocator, data, index)).?;
    defer testing.allocator.free(out);
    try testing.expectEqual(font_file.metrics(data, index).?, font_file.metrics(out, 0).?);
    // もう可変ではない
    try testing.expectEqual(null, try regular(testing.allocator, out, 0));
}

test "壊れたデータで落ちない" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data, const index = sample(a) orelse return error.SkipZigTest;
    var random: std.Random.DefaultPrng = .init(1);
    const r = random.random();
    // 字形を減らして速くする
    const copy = try a.dupe(u8, data);
    const maxp = tableOf(copy, index, "maxp").?;
    const loca = tableOf(copy, index, "loca").?;
    const gvar = tableOf(copy, index, "gvar").?;
    const glyf = tableOf(copy, index, "glyf").?;
    std.mem.writeInt(u16, @constCast(maxp[4..6]), 200, .big);
    for (0..300) |i| {
        const target: []u8 = @constCast(switch (i % 4) {
            0 => glyf[0..@min(glyf.len, 20000)],
            1 => loca[0..800],
            2 => gvar[0..@min(gvar.len, 900)],
            else => gvar[@min(gvar.len - 1, int(u32, gvar, 16) orelse 0)..][0..@min(20000, gvar.len - @min(gvar.len - 1, int(u32, gvar, 16) orelse 0))],
        });
        var old: [8]struct { usize, u8 } = undefined;
        for (&old) |*o| {
            const at = r.uintLessThan(usize, target.len);
            o.* = .{ at, target[at] };
            target[at] = r.int(u8);
        }
        if (try regular(testing.allocator, copy, index)) |out| testing.allocator.free(out);
        // 時々は、壊れを重ねる
        if (i % 3 != 0) {
            var k = old.len;
            while (k > 0) : (k -= 1) target[old[k - 1][0]] = old[k - 1][1];
        }
    }
}
