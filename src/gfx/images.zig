//! 1つのペインの画像。端末の出力から命令を抜き出し、文字と順序をそろえて反映する。

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("../vt/core.zig");
const Grid = @import("../vt/grid.zig").Grid;
const Splitter = @import("../vt/splitter.zig").Splitter;
const Kitty = @import("kitty.zig").Kitty;
const Layer = @import("image_layer.zig").Layer;

pub const Reply = struct {
    context: *anyopaque,
    send: *const fn (context: *anyopaque, text: []const u8) void,
};

pub const Images = struct {
    splitter: Splitter,
    kitty: Kitty,
    /// 通常画面と代替画面
    layers: [2]Layer,

    pub fn init(gpa: Allocator) Images {
        return .{ .splitter = .{ .gpa = gpa }, .kitty = .{ .gpa = gpa }, .layers = @splat(.{ .gpa = gpa }) };
    }

    pub fn deinit(self: *Images) void {
        self.splitter.deinit();
        self.kitty.deinit();
        for (&self.layers) |*layer| layer.deinit();
    }

    pub fn active(self: *Images, grid: *const Grid) *Layer {
        return &self.layers[@intFromBool(grid.alternate_active)];
    }

    /// 端末の出力を反映する。cell は1セルの画素数
    pub fn write(self: *Images, vt: *core.VtCore, grid: *const Grid, bytes: []const u8, cell: [2]u16, reply: Reply) void {
        var rest = bytes;
        while (self.splitter.next(&rest)) |piece| switch (piece) {
            .text => |text| vt.write(text),
            .graphics => |text| {
                const outcome = self.kitty.handle(text, .{
                    .layer = self.active(grid),
                    .base = grid.firstVisible(),
                    .size = grid.size,
                    .cursor = .{ .row = vt.cursor().row, .col = @min(vt.cursor().col, grid.size.cols - 1) },
                    .cell = cell,
                });
                if (outcome.reply.len > 0) reply.send(reply.context, outcome.reply);
                if (outcome.move) |move| {
                    // 下端なら画面を送る。先に置いてあるので、画像も一緒に動く
                    for (0..move.rows) |_| vt.write("\x1bD");
                    var buf: [16]u8 = undefined;
                    vt.write(std.fmt.bufPrint(&buf, "\x1b[{d}C", .{move.cols}) catch unreachable);
                }
            },
        };
    }

    /// VtCore の通知を、Grid と画像の両方に反映する
    pub fn applyTo(self: *Images, grid: *Grid, event: core.Event) void {
        const base = grid.firstVisible();
        grid.apply(event);
        const layer = self.active(grid);
        switch (event) {
            .scroll => |s| if (s.up != 0 and s.rect.left == 0 and s.rect.right == grid.size.cols) {
                const height = s.rect.bottom - s.rect.top;
                layer.scroll(base, grid.size.rows, s.rect.top, s.rect.bottom, std.math.clamp(s.up, -@as(i32, height), height));
                self.prune(grid);
            },
            .erase => |e| {
                const r = e.rect;
                const all = r.top == 0 and r.left == 0 and r.bottom == grid.size.rows and r.right == grid.size.cols;
                if (all and !e.selective) layer.eraseScreen(base, grid.size.rows);
            },
            .prop => |prop| if (prop == .alt_screen and prop.alt_screen) self.layers[1].clear(),
            .resize => {
                self.layers[0].follow(grid);
                self.prune(grid);
            },
            .clear_scrollback => self.prune(grid),
            else => {},
        }
    }

    /// 読める行がなくなった画像を捨てる
    fn prune(self: *Images, grid: *const Grid) void {
        const rows = grid.size.rows;
        self.layers[0].keepLines(grid.primary.base - grid.history.len, grid.primary.base + rows);
        self.layers[1].keepLines(grid.alternate.base, grid.alternate.base + rows);
    }
};
