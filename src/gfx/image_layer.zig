//! 1つの画面（通常または代替）に置かれた画像。位置は Grid の通し行番号で持ち、スクロールと消去に追従する。

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("../vt/core.zig");
const Grid = @import("../vt/grid.zig").Grid;

/// 1つの画面が持てる画素の合計。超えたら古いものから捨てる
const max_bytes = 256 * 1024 * 1024;
const max_images = 4096;
const max_placements = 4096;

pub const Image = struct {
    /// 全画面、全ペインで重ならない番号。テクスチャの対応に使う
    serial: u64,
    /// アプリが付けた番号。0 は番号なしで、置いたものが消えれば画像も消える
    id: u32,
    number: u32,
    width: u32,
    height: u32,
    /// RGBA
    pixels: []u8,
};

pub const Placement = struct {
    serial: u64,
    /// アプリが付けた番号。0 なら同じ画像をいくつでも置ける
    id: u32 = 0,
    /// 左上のセル。履歴より上へ流れると負にもなりうる
    line: i64,
    col: u16,
    /// 占めるセルの数
    rows: u32,
    cols: u32,
    /// 描く範囲。左上のセルからの、セル単位の位置と大きさ
    offset: [2]f32 = .{ 0, 0 },
    size: [2]f32,
    /// 画像のどこを使うか。0 から 1
    uv0: [2]f32 = .{ 0, 0 },
    uv1: [2]f32 = .{ 1, 1 },
    z: i32 = 0,
    /// 範囲内のスクロールで、上と下から切り取られた行数
    cut_top: u32 = 0,
    cut_bottom: u32 = 0,

    /// 見えている行の範囲。to は含まない
    fn from(self: Placement) i64 {
        return self.line + self.cut_top;
    }

    fn to(self: Placement) i64 {
        return self.line + self.rows - self.cut_bottom;
    }

    pub fn covers(self: Placement, line: i64, col: u32) bool {
        return line >= self.from() and line < self.to() and col >= self.col and col < self.col + self.cols;
    }
};

/// 文字を目印にして出す画像の、大きさの指定。それだけでは見えない（placeholder.zig）
pub const Virtual = struct {
    serial: u64,
    id: u32,
    rows: u32,
    cols: u32,
    /// 画像のどこを使うか。0 から 1
    uv0: [2]f32,
    uv1: [2]f32,
    /// 使う部分の画素数
    size: [2]f32,

    /// 行 row の、列 col から続く count セルに見える部分。x と y は、その左上からのセル単位。
    /// 縦横比を保って枠の中央に置くので、何も見えないセルもある
    pub fn tile(self: Virtual, row: u32, col: u32, count: u32, cell: [2]f32) ?Quad {
        const cols: f32 = @floatFromInt(self.cols);
        const rows: f32 = @floatFromInt(self.rows);
        if (row >= self.rows or col >= self.cols) return null;
        const scale = @min(cols * cell[0] / self.size[0], rows * cell[1] / self.size[1]);
        const w = self.size[0] * scale / cell[0];
        const h = self.size[1] * scale / cell[1];
        const left = (cols - w) / 2;
        const top = (rows - h) / 2;
        const x: f32 = @floatFromInt(col);
        const y: f32 = @floatFromInt(row);
        const x0 = @max(x, left);
        const y0 = @max(y, top);
        const x1 = @min(x + @as(f32, @floatFromInt(count)), left + w);
        const y1 = @min(y + 1, top + h);
        if (x1 <= x0 or y1 <= y0) return null;
        const du = (self.uv1[0] - self.uv0[0]) / w;
        const dv = (self.uv1[1] - self.uv0[1]) / h;
        return .{
            .x0 = x0 - x,
            .y0 = y0 - y,
            .x1 = x1 - x,
            .y1 = y1 - y,
            .uv0 = .{ self.uv0[0] + (x0 - left) * du, self.uv0[1] + (y0 - top) * dv },
            .uv1 = .{ self.uv0[0] + (x1 - left) * du, self.uv0[1] + (y1 - top) * dv },
        };
    }
};

/// 描く四角。x と y は左上からのセル単位
pub const Quad = struct { x0: f32, y0: f32, x1: f32, y1: f32, uv0: [2]f32, uv1: [2]f32 };

/// 見えている部分だけを切り出す。top は一番上に見せる行の番号
pub fn quad(p: Placement, top: u64, size: core.Size) ?Quad {
    const shift: f32 = @floatFromInt(std.math.clamp(p.line - @as(i64, @intCast(top)), -100_000, 100_000));
    const x = @as(f32, @floatFromInt(p.col)) + p.offset[0];
    const y = shift + p.offset[1];
    const x0 = x;
    const x1 = @min(x + p.size[0], @as(f32, @floatFromInt(size.cols)));
    const y0 = @max(y, 0, shift + @as(f32, @floatFromInt(p.cut_top)));
    const y1 = @min(y + p.size[1], @as(f32, @floatFromInt(size.rows)), shift + @as(f32, @floatFromInt(p.rows - p.cut_bottom)));
    if (x1 <= x0 or y1 <= y0) return null;
    const du = (p.uv1[0] - p.uv0[0]) / p.size[0];
    const dv = (p.uv1[1] - p.uv0[1]) / p.size[1];
    return .{
        .x0 = x0,
        .y0 = y0,
        .x1 = x1,
        .y1 = y1,
        .uv0 = .{ p.uv0[0], p.uv0[1] + (y0 - y) * dv },
        .uv1 = .{ p.uv0[0] + (x1 - x) * du, p.uv0[1] + (y1 - y) * dv },
    };
}

/// メインスレッドだけが使う
var next_serial: u64 = 1;

pub const Layer = struct {
    gpa: Allocator,
    /// 古い順
    images: std.ArrayList(Image) = .empty,
    /// 重なる順。奥が先
    placements: std.ArrayList(Placement) = .empty,
    /// 古い順
    virtuals: std.ArrayList(Virtual) = .empty,
    bytes: usize = 0,
    limit: usize = max_bytes,

    pub fn deinit(self: *Layer) void {
        for (self.images.items) |image| self.gpa.free(image.pixels);
        self.images.deinit(self.gpa);
        self.placements.deinit(self.gpa);
        self.virtuals.deinit(self.gpa);
    }

    pub fn clear(self: *Layer) void {
        for (self.images.items) |image| self.gpa.free(image.pixels);
        self.images.clearRetainingCapacity();
        self.placements.clearRetainingCapacity();
        self.virtuals.clearRetainingCapacity();
        self.bytes = 0;
    }

    pub fn find(self: *const Layer, id: u32) ?*const Image {
        if (id == 0) return null;
        for (self.images.items) |*image| if (image.id == id) return image;
        return null;
    }

    pub fn bySerial(self: *const Layer, serial: u64) ?*const Image {
        for (self.images.items) |*image| if (image.serial == serial) return image;
        return null;
    }

    /// 同じ number のうち、一番新しいもの
    pub fn findNumber(self: *const Layer, number: u32) ?*const Image {
        var i = self.images.items.len;
        while (i > 0) {
            i -= 1;
            if (self.images.items[i].number == number) return &self.images.items[i];
        }
        return null;
    }

    pub fn unusedId(self: *const Layer) u32 {
        // アプリが自分で選びがちな小さい番号を避ける
        var id: u32 = 0x4000_0000;
        while (self.find(id) != null) id += 1;
        return id;
    }

    /// 成功したら `pixels` を引き取る。同じ番号の画像があれば置き換える
    pub fn add(self: *Layer, id: u32, number: u32, width: u32, height: u32, pixels: []u8) error{ OutOfMemory, TooLarge }!u64 {
        if (pixels.len > self.limit) return error.TooLarge;
        if (self.find(id)) |old| self.removeSerial(old.serial);
        while (self.bytes + pixels.len > self.limit or self.images.items.len >= max_images) self.evict();
        const serial = next_serial;
        try self.images.append(self.gpa, .{
            .serial = serial,
            .id = id,
            .number = number,
            .width = width,
            .height = height,
            .pixels = pixels,
        });
        next_serial += 1;
        self.bytes += pixels.len;
        return serial;
    }

    /// 画面に出ていない古いものから、なければ一番古いものを捨てる
    fn evict(self: *Layer) void {
        const victim = for (self.images.items) |image| {
            if (!self.isPlaced(image.serial)) break image.serial;
        } else self.images.items[0].serial;
        self.removeSerial(victim);
    }

    fn isPlaced(self: *const Layer, serial: u64) bool {
        for (self.placements.items) |p| if (p.serial == serial) return true;
        for (self.virtuals.items) |v| if (v.serial == serial) return true;
        return false;
    }

    pub fn removeSerial(self: *Layer, serial: u64) void {
        var i: usize = 0;
        while (i < self.placements.items.len) {
            if (self.placements.items[i].serial == serial) _ = self.placements.orderedRemove(i) else i += 1;
        }
        self.removeVirtuals(serial, 0);
        for (self.images.items, 0..) |image, k| if (image.serial == serial) {
            self.bytes -= image.pixels.len;
            self.gpa.free(image.pixels);
            _ = self.images.orderedRemove(k);
            return;
        };
    }

    /// 同じ画像の同じ番号（0 以外）があれば置き換える
    pub fn place(self: *Layer, p: Placement) Allocator.Error!void {
        if (p.id != 0) for (self.placements.items, 0..) |old, i| if (old.serial == p.serial and old.id == p.id) {
            _ = self.placements.orderedRemove(i);
            break;
        };
        if (self.placements.items.len >= max_placements) _ = self.placements.orderedRemove(0);
        var i = self.placements.items.len;
        while (i > 0 and self.placements.items[i - 1].z > p.z) i -= 1;
        try self.placements.insert(self.gpa, i, p);
    }

    /// 同じ画像の同じ番号があれば置き換える
    pub fn placeVirtual(self: *Layer, v: Virtual) Allocator.Error!void {
        for (self.virtuals.items, 0..) |old, i| if (old.serial == v.serial and old.id == v.id) {
            _ = self.virtuals.orderedRemove(i);
            break;
        };
        if (self.virtuals.items.len >= max_placements) _ = self.virtuals.orderedRemove(0);
        try self.virtuals.append(self.gpa, v);
    }

    /// placement が 0 なら、番号のないものを優先し、なければ一番新しいもの
    pub fn findVirtual(self: *const Layer, image: u32, placement: u32) ?*const Virtual {
        const serial = (self.find(image) orelse return null).serial;
        var newest: ?*const Virtual = null;
        for (self.virtuals.items) |*v| if (v.serial == serial) {
            if (v.id == placement) return v;
            newest = v;
        };
        return if (placement == 0) newest else null;
    }

    /// placement が 0 なら、その画像のすべて
    pub fn removeVirtuals(self: *Layer, serial: u64, placement: u32) void {
        var i: usize = 0;
        while (i < self.virtuals.items.len) {
            const v = self.virtuals.items[i];
            if (v.serial == serial and (placement == 0 or v.id == placement)) _ = self.virtuals.orderedRemove(i) else i += 1;
        }
    }

    /// 条件に合うものを消す。free なら、どこにも置かれなくなった画像も消す
    pub fn removeWhere(self: *Layer, context: anytype, free: bool) void {
        var i: usize = 0;
        while (i < self.placements.items.len) {
            const p = self.placements.items[i];
            if (!context.matches(p)) {
                i += 1;
                continue;
            }
            _ = self.placements.orderedRemove(i);
            const image = self.bySerial(p.serial) orelse continue;
            if ((free or image.id == 0) and !self.isPlaced(p.serial)) {
                const before = self.placements.items.len;
                self.removeSerial(p.serial);
                std.debug.assert(before == self.placements.items.len);
            }
        }
    }

    /// 置かれていない画像も含めて、番号で消す
    pub fn removeUnplaced(self: *Layer, first: u32, last: u32) void {
        var i: usize = 0;
        while (i < self.images.items.len) {
            const image = self.images.items[i];
            if (image.id >= first and image.id <= last and image.id != 0 and !self.isPlaced(image.serial)) {
                self.removeSerial(image.serial);
            } else i += 1;
        }
    }

    // ---- 画面の変化に追従する ----

    const Lines = struct {
        from: i64,
        to: i64,

        /// 見えている部分が少しでも重なる
        pub fn matches(self: Lines, p: Placement) bool {
            return p.from() < self.to and p.to() > self.from;
        }
    };

    /// 画面全体が消された。base は一番上の行の番号
    pub fn eraseScreen(self: *Layer, base: u64, rows: u16) void {
        self.removeWhere(Lines{ .from = @intCast(base), .to = @intCast(base + rows) }, false);
    }

    /// 画面の幅が変わって文字が並べ直された。左上のセルにあった文字に付いていく
    pub fn follow(self: *Layer, grid: *const Grid) void {
        for (self.placements.items) |*p| {
            // 履歴より上から始まるものは、行の番号が変わらない
            const line = std.math.cast(u64, p.line) orelse continue;
            const moved = grid.follow(.{ .line = line, .col = p.col }) orelse continue;
            p.line = @intCast(moved.line);
            p.col = moved.col;
        }
    }

    /// oldest より前と、end 以降の行だけにあるものを捨てる
    pub fn keepLines(self: *Layer, oldest: u64, end: u64) void {
        const Outside = struct {
            from: i64,
            to: i64,
            pub fn matches(c: @This(), p: Placement) bool {
                return p.to() <= c.from or p.from() >= c.to;
            }
        };
        self.removeWhere(Outside{ .from = @intCast(oldest), .to = @intCast(end) }, false);
    }

    /// 行の範囲を up 行だけ上へ送った（負なら下）。base は送る前の一番上の行の番号、
    /// rows は画面の行数
    pub fn scroll(self: *Layer, base: u64, rows: u16, top: u16, bottom: u16, up: i32) void {
        const first: i64 = @as(i64, @intCast(base)) + top;
        const last: i64 = @as(i64, @intCast(base)) + bottom;
        var gone = false;
        for (self.placements.items) |*p| {
            // 上端からのスクロールでは、範囲の中の行の番号が変わらず、下の行の番号が変わる
            if (top == 0 and up > 0) {
                // 画面全体なら下の行はない。はみ出した大きな画像も、一緒に流れる
                if (bottom < rows and p.to() > last) p.line += up;
                continue;
            }
            // 範囲からはみ出しているものは、動かさない。画面の下に隠れている分は数えない
            if (p.from() < first or p.from() >= last or (p.to() > last and bottom < rows)) continue;
            p.line -= up;
            if (up > 0) p.cut_top += @intCast(@max(0, first - p.from())) else p.cut_bottom += @intCast(@max(0, p.to() - last));
            if (p.cut_top + p.cut_bottom >= p.rows) gone = true;
        }
        const Empty = struct {
            pub fn matches(_: @This(), p: Placement) bool {
                return p.cut_top + p.cut_bottom >= p.rows;
            }
        };
        if (gone) self.removeWhere(Empty{}, false);
    }
};
