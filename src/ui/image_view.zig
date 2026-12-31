//! 画像を描く。画像ごとに OpenGL のテクスチャを1つ作り、消えた画像の分を片付ける。

const std = @import("std");
const Allocator = std.mem.Allocator;
const im = @import("imshim.zig");
const core = @import("../vt/core.zig");
const image_layer = @import("../gfx/image_layer.zig");
const Layer = image_layer.Layer;
const placeholder = @import("../gfx/placeholder.zig");
const Grid = @import("../vt/grid.zig").Grid;
const Tab = @import("../app/tabs.zig").Tab;

/// 重なりの順。kitty の仕様で決まっている
pub const Band = enum {
    /// 背景色よりも奥
    behind_background,
    /// 文字の奥
    behind_text,
    /// 文字の手前
    front,

    fn of(z: i32) Band {
        if (z >= 0) return .front;
        return if (z < -1_073_741_824) .behind_background else .behind_text;
    }
};

/// 画像とその置き場所。grid_view が文字との重なりに合わせて呼ぶ
pub const ImageView = struct {
    cache: *Cache,
    layer: *const Layer,
    size: core.Size,
    top: u64,
    x: f32,
    y: f32,
    cell_width: f32,
    cell_height: f32,

    /// band の画像が、このセルに重なっている
    pub fn covers(self: ImageView, band: Band, row: usize, col: usize, width: usize) bool {
        const x: f32 = @floatFromInt(col);
        const y: f32 = @floatFromInt(row);
        for (self.layer.placements.items) |p| {
            if (Band.of(p.z) != band) continue;
            const q = image_layer.quad(p, self.top, self.size) orelse continue;
            if (q.x0 < x + @as(f32, @floatFromInt(width)) and q.x1 > x and q.y0 < y + 1 and q.y1 > y) return true;
        }
        return false;
    }

    pub fn draw(self: ImageView, band: Band) void {
        for (self.layer.placements.items) |p| {
            if (Band.of(p.z) != band) continue;
            const q = image_layer.quad(p, self.top, self.size) orelse continue;
            const texture = self.cache.get(self.layer.bySerial(p.serial) orelse continue) orelse continue;
            im.im_image(
                texture,
                self.x + q.x0 * self.cell_width,
                self.y + q.y0 * self.cell_height,
                self.x + q.x1 * self.cell_width,
                self.y + q.y1 * self.cell_height,
                q.uv0[0],
                q.uv0[1],
                q.uv1[0],
                q.uv1[1],
            );
        }
    }
};

/// 文字を目印にした画像を描く。背景と文字の間に出す
pub fn drawPlaceholders(self: ImageView, grid: *const Grid) void {
    if (self.layer.virtuals.items.len == 0) return;
    for (0..self.size.rows) |row| {
        const line = grid.line(self.top + row) orelse continue;
        var reader: placeholder.Reader = .{};
        // 同じ画像の続きは、まとめて描く
        var run: ?struct { ref: placeholder.Ref, start: usize, count: u32 } = null;
        for (0..self.size.cols + 1) |col| {
            const ref = if (col < self.size.cols) reader.next(line.get(col)) else null;
            if (run) |*r| {
                if (ref) |new| if (new.image == r.ref.image and new.placement == r.ref.placement and
                    new.row == r.ref.row and new.col == r.ref.col + r.count)
                {
                    r.count += 1;
                    continue;
                };
                drawRun(self, r.ref, row, r.start, r.count);
            }
            run = if (ref) |new| .{ .ref = new, .start = col, .count = 1 } else null;
        }
    }
}

fn drawRun(self: ImageView, ref: placeholder.Ref, row: usize, col: usize, count: u32) void {
    const v = self.layer.findVirtual(ref.image, ref.placement) orelse return;
    const q = v.tile(ref.row, ref.col, count, .{ self.cell_width, self.cell_height }) orelse return;
    const texture = self.cache.get(self.layer.bySerial(v.serial) orelse return) orelse return;
    const x = self.x + @as(f32, @floatFromInt(col)) * self.cell_width;
    const y = self.y + @as(f32, @floatFromInt(row)) * self.cell_height;
    im.im_image(
        texture,
        x + q.x0 * self.cell_width,
        y + q.y0 * self.cell_height,
        x + q.x1 * self.cell_width,
        y + q.y1 * self.cell_height,
        q.uv0[0],
        q.uv0[1],
        q.uv1[0],
        q.uv1[1],
    );
}

pub const Cache = struct {
    gpa: Allocator,
    /// 画像の serial からテクスチャへ。0 は作れなかったもの
    textures: std.array_hash_map.Auto(u64, u32) = .empty,

    /// im_shutdown より先に呼ぶ
    pub fn deinit(self: *Cache) void {
        for (self.textures.values()) |texture| if (texture != 0) im.im_texture_destroy(texture);
        self.textures.deinit(self.gpa);
    }

    fn get(self: *Cache, image: *const image_layer.Image) ?u32 {
        const entry = self.textures.getOrPut(self.gpa, image.serial) catch return null;
        if (!entry.found_existing) {
            entry.value_ptr.* = im.im_texture_create(@intCast(image.width), @intCast(image.height), image.pixels.ptr);
        }
        return if (entry.value_ptr.* == 0) null else entry.value_ptr.*;
    }

    /// 描く前に呼び、どのタブのどの画面からも消えた画像の分を片付ける
    pub fn sweep(self: *Cache, tabs: []const *Tab) void {
        var i: usize = 0;
        while (i < self.textures.count()) {
            const serial = self.textures.keys()[i];
            const alive = for (tabs) |tab| {
                if (has(&tab.pane.images.layers, serial)) break true;
            } else false;
            if (alive) {
                i += 1;
                continue;
            }
            const texture = self.textures.values()[i];
            if (texture != 0) im.im_texture_destroy(texture);
            self.textures.swapRemoveAt(i);
        }
    }

    fn has(layers: []const Layer, serial: u64) bool {
        for (layers) |*layer| if (layer.bySerial(serial) != null) return true;
        return false;
    }
};
