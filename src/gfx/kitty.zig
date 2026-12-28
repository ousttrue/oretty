//! Kitty Graphics Protocol の命令を解釈する。公開されている仕様書から書いた。
//!
//! ファイルや共有メモリからの読み込みは受け付けない。出力を表示しただけで、
//! 手元のファイルを読んだり消したりされるため。

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("../vt/core.zig");
const png = @import("png.zig");
const image_layer = @import("image_layer.zig");
const Layer = image_layer.Layer;
const Placement = image_layer.Placement;

/// 圧縮されたデータの上限。画素のままのデータは、画素数から決まる
const max_compressed = 64 * 1024 * 1024;
/// 1つの画像が占めるセルの上限
const max_cells = 4096;

const Command = struct {
    action: u8 = 't',
    quiet: u32 = 0,
    format: u32 = 32,
    medium: u8 = 'd',
    compression: u8 = 0,
    delete: u8 = 'a',
    id: u32 = 0,
    number: u32 = 0,
    placement: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    more: bool = false,
    /// 使う範囲
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    /// セルの中の位置（画素）
    cell_x: u32 = 0,
    cell_y: u32 = 0,
    cols: u32 = 0,
    rows: u32 = 0,
    z: i32 = 0,
    keep_cursor: bool = false,
    virtual: bool = false,
    /// 対応しているかを尋ねる操作。0 なら、ふつうの問い合わせ
    feature: u8 = 0,
    /// ほかの画像を基準に置く指定
    relative: bool = false,
    /// 分割の続きとみなせない項目が書かれていた
    fresh: bool = false,
    payload: []const u8 = "",

    /// 形が不正なら null
    fn parse(text: []const u8) ?Command {
        var self: Command = .{};
        const end = std.mem.indexOfScalar(u8, text, ';') orelse text.len;
        if (end < text.len) self.payload = text[end + 1 ..];
        if (end == 0) return self;
        var it = std.mem.splitScalar(u8, text[0..end], ',');
        while (it.next()) |item| {
            if (item.len < 3 or item[1] != '=') return null;
            const value = item[2..];
            switch (item[0]) {
                'm', 'q' => {},
                // 続きにも同じ値を書くアプリがある
                'i', 'I', 'p' => {},
                'a' => if (value[0] != 't' and value[0] != 'T' and value[0] != 'q') {
                    self.fresh = true;
                },
                else => self.fresh = true,
            }
            switch (item[0]) {
                'a', 't', 'o', 'd', 'e' => |k| {
                    if (value.len != 1) return null;
                    switch (k) {
                        'a' => self.action = value[0],
                        't' => self.medium = value[0],
                        'o' => self.compression = value[0],
                        'd' => self.delete = value[0],
                        'e' => self.feature = value[0],
                        else => unreachable,
                    }
                },
                'z' => self.z = std.fmt.parseInt(i32, value, 10) catch return null,
                'H', 'V' => {},
                else => |k| {
                    const n = std.fmt.parseInt(u32, value, 10) catch return null;
                    switch (k) {
                        'q' => self.quiet = n,
                        'f' => self.format = n,
                        'i' => self.id = n,
                        'I' => self.number = n,
                        'p' => self.placement = n,
                        's' => self.width = n,
                        'v' => self.height = n,
                        'm' => self.more = n != 0,
                        'x' => self.x = n,
                        'y' => self.y = n,
                        'w' => self.w = n,
                        'h' => self.h = n,
                        'X' => self.cell_x = n,
                        'Y' => self.cell_y = n,
                        'c' => self.cols = n,
                        'r' => self.rows = n,
                        'C' => self.keep_cursor = n == 1,
                        'U' => self.virtual = n == 1,
                        'P', 'Q' => self.relative = n != 0,
                        else => {}, // 知らない項目は無視する
                    }
                },
            }
        }
        return self;
    }
};

const Failure = error{ Invalid, NotFound, NoData, TooLarge, BadPng, Unsupported, OutOfMemory };

fn describe(err: Failure) []const u8 {
    return switch (err) {
        error.Invalid => "EINVAL:invalid argument",
        error.NotFound => "ENOENT:image not found",
        error.NoData => "ENODATA:insufficient image data",
        error.TooLarge => "EFBIG:image too large",
        error.BadPng => "EBADPNG:invalid PNG data",
        error.Unsupported => "ENOTSUP:not supported",
        error.OutOfMemory => "ENOMEM:out of memory",
    };
}

/// 命令を受けたときの画面の様子
pub const Context = struct {
    layer: *Layer,
    /// 画面の一番上の行の番号
    base: u64,
    size: core.Size,
    cursor: core.Pos,
    /// 1セルの画素数
    cell: [2]u16,
};

pub const Outcome = struct {
    /// PTY へ返す。次の `handle` まで有効
    reply: []const u8 = "",
    /// カーソルを進めるセルの数。下へ rows、右へ cols
    move: ?struct { rows: u16, cols: u16 } = null,
    changed: bool = false,
};

pub const Kitty = struct {
    gpa: Allocator,
    /// 分割して受け取っている途中のもの
    pending: ?struct { command: Command, failure: ?Failure = null } = null,
    data: std.ArrayList(u8) = .empty,
    reply_buf: [320]u8 = undefined,

    pub fn deinit(self: *Kitty) void {
        self.data.deinit(self.gpa);
    }

    /// text は `ESC _ G` と終端を除いた中身
    pub fn handle(self: *Kitty, text: []const u8, context: Context) Outcome {
        const command = Command.parse(text) orelse return .{};
        if (self.pending) |*pending| {
            if (!command.fresh) {
                pending.command.quiet = @max(pending.command.quiet, command.quiet);
                self.receive(command.payload);
                return if (command.more) .{} else self.finish(context);
            }
            self.drop();
        }
        switch (command.action) {
            't', 'T', 'q' => {
                if (command.action == 'q' and command.feature != 0) return self.describeFeature(command);
                self.pending = .{ .command = command, .failure = check(command) };
                self.pending.?.command.payload = "";
                self.receive(command.payload);
                return if (command.more) .{} else self.finish(context);
            },
            'p' => {
                const image = (if (command.number != 0 and command.id == 0)
                    context.layer.findNumber(command.number)
                else
                    context.layer.find(command.id)) orelse return self.respond(command, error.NotFound);
                var answer = command;
                answer.id = image.id;
                return self.put(answer, image.serial, context);
            },
            'd' => {
                erase(command, context);
                return .{ .changed = true };
            },
            else => return self.respond(command, error.Unsupported),
        }
    }

    fn check(c: Command) ?Failure {
        if (c.id != 0 and c.number != 0) return error.Invalid;
        if (c.medium != 'd') return error.Unsupported;
        if (c.compression != 0 and c.compression != 'z') return error.Invalid;
        const limits: png.Limits = .{};
        switch (c.format) {
            100 => {},
            24, 32 => {
                if (c.width == 0 or c.height == 0) return error.Invalid;
                if (c.width > limits.side or c.height > limits.side) return error.TooLarge;
                if (@as(u64, c.width) * c.height > limits.pixels) return error.TooLarge;
            },
            else => return error.Invalid,
        }
        return null;
    }

    /// 画素のままのデータの大きさ
    fn rawSize(c: Command) usize {
        return @as(usize, c.width) * c.height * (c.format / 8);
    }

    fn receive(self: *Kitty, payload: []const u8) void {
        const pending = &self.pending.?;
        if (pending.failure != null) return;
        self.append(pending.command, payload) catch |err| {
            pending.failure = err;
            self.data.clearAndFree(self.gpa);
        };
    }

    fn append(self: *Kitty, command: Command, payload: []const u8) Failure!void {
        const decoder = std.base64.standard_no_pad.Decoder;
        const text = std.mem.trimEnd(u8, payload, "=");
        const len = decoder.calcSizeForSlice(text) catch return error.Invalid;
        const limit = if (command.format == 100 or command.compression != 0) max_compressed else rawSize(command);
        if (self.data.items.len + len > limit) return error.TooLarge;
        decoder.decode(try self.data.addManyAsSlice(self.gpa, len), text) catch return error.Invalid;
    }

    fn drop(self: *Kitty) void {
        self.pending = null;
        self.data.clearAndFree(self.gpa);
    }

    fn finish(self: *Kitty, context: Context) Outcome {
        const pending = self.pending.?;
        defer self.drop();
        const command = pending.command;
        if (pending.failure) |err| return self.respond(command, err);
        const image = self.load(command) catch |err| return self.respond(command, err);
        const layer = context.layer;
        // 番号がなければ、後から指せない。置かないなら持つ意味がない
        const named = command.id != 0 or command.number != 0;
        if (command.action == 'q' or (command.action == 't' and !named)) {
            self.gpa.free(image.pixels);
            return self.respond(command, null);
        }
        var answer = command;
        if (command.number != 0) answer.id = layer.unusedId();
        const serial = layer.add(answer.id, command.number, image.width, image.height, image.pixels) catch |err| {
            self.gpa.free(image.pixels);
            return self.respond(answer, err);
        };
        if (command.action == 'T') return self.put(answer, serial, context);
        var outcome = self.respond(answer, null);
        outcome.changed = true; // 同じ番号の古い画像が消えたかもしれない
        return outcome;
    }

    fn load(self: *Kitty, c: Command) Failure!png.Image {
        if (c.compression == 0) return self.convert(c, self.data.items);
        if (c.format == 100) {
            // PNG をさらに圧縮したもの。元の大きさは分からない
            const out = try self.inflate(max_compressed);
            defer self.gpa.free(out);
            return self.convert(c, out);
        }
        const out = try self.inflate(rawSize(c));
        defer self.gpa.free(out);
        return self.convert(c, out);
    }

    /// 最大 limit バイトまで展開する。それより長い分は捨てる
    fn inflate(self: *Kitty, limit: usize) Failure![]u8 {
        const flate = std.compress.flate;
        const window = try self.gpa.alloc(u8, flate.max_window_len);
        defer self.gpa.free(window);
        var input: std.Io.Reader = .fixed(self.data.items);
        var stream: flate.Decompress = .init(&input, .zlib, window);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(self.gpa);
        while (out.items.len < limit) {
            const old = out.items.len;
            const room = try out.addManyAsSlice(self.gpa, @min(limit - old, 256 * 1024));
            const n = stream.reader.readSliceShort(room) catch return error.Invalid;
            out.shrinkRetainingCapacity(old + n);
            if (n < room.len) break;
        }
        return out.toOwnedSlice(self.gpa);
    }

    fn convert(self: *Kitty, c: Command, data: []const u8) Failure!png.Image {
        if (c.format == 100) return png.decode(self.gpa, data, .{});
        if (data.len < rawSize(c)) return error.NoData;
        const count = @as(usize, c.width) * c.height;
        const pixels = try self.gpa.alloc(u8, count * 4);
        if (c.format == 32) {
            @memcpy(pixels, data[0 .. count * 4]);
        } else for (0..count) |i| {
            pixels[i * 4 ..][0..4].* = data[i * 3 ..][0..3].* ++ [1]u8{255};
        }
        return .{ .width = c.width, .height = c.height, .pixels = pixels };
    }

    // ---- 置く ----

    fn put(self: *Kitty, c: Command, serial: u64, context: Context) Outcome {
        const image = context.layer.bySerial(serial).?;
        const p = arrange(c, image, context) catch |err| {
            // 番号のない画像は、置けなければ残さない
            if (c.id == 0) context.layer.removeSerial(serial);
            return self.respond(c, err);
        };
        if (c.virtual) context.layer.placeVirtual(.{
            .serial = serial,
            .id = c.placement,
            .rows = p.rows,
            .cols = p.cols,
            .uv0 = p.uv0,
            .uv1 = p.uv1,
            .size = .{
                (p.uv1[0] - p.uv0[0]) * @as(f32, @floatFromInt(image.width)),
                (p.uv1[1] - p.uv0[1]) * @as(f32, @floatFromInt(image.height)),
            },
        }) catch |err| return self.respond(c, err) else context.layer.place(p) catch |err| return self.respond(c, err);
        var outcome = self.respond(c, null);
        outcome.changed = true;
        if (!c.keep_cursor and !c.virtual) outcome.move = .{ .rows = @intCast(p.rows - 1), .cols = @intCast(p.cols) };
        return outcome;
    }

    fn arrange(c: Command, image: *const image_layer.Image, context: Context) Failure!Placement {
        // ほかの画像を基準にする置き方は、まだない
        if (c.relative) return error.Unsupported;
        // 番号がなければ、文字から指せない
        if (c.virtual and c.id == 0) return error.Invalid;
        if (c.x >= image.width or c.y >= image.height) return error.Invalid;
        const w = if (c.w == 0) image.width - c.x else @min(c.w, image.width - c.x);
        const h = if (c.h == 0) image.height - c.y else @min(c.h, image.height - c.y);

        const cell = [2]f64{ @floatFromInt(@max(1, context.cell[0])), @floatFromInt(@max(1, context.cell[1])) };
        const dx = if (c.virtual) 0 else @min(@as(f64, @floatFromInt(c.cell_x)), cell[0] - 1) / cell[0];
        const dy = if (c.virtual) 0 else @min(@as(f64, @floatFromInt(c.cell_y)), cell[1] - 1) / cell[1];
        const fw: f64 = @floatFromInt(w);
        const fh: f64 = @floatFromInt(h);
        // どちらもセル単位
        var width = fw / cell[0];
        var height = fh / cell[1];
        if (c.cols != 0) width = @as(f64, @floatFromInt(c.cols)) - dx;
        if (c.rows != 0) height = @as(f64, @floatFromInt(c.rows)) - dy;
        // 片方だけなら、もう片方は縦横比から決める
        if (c.cols != 0 and c.rows == 0) height = width * cell[0] * fh / fw / cell[1];
        if (c.rows != 0 and c.cols == 0) width = height * cell[1] * fw / fh / cell[0];
        // 計算の誤差で1セル増えないように、ごく小さい分は見逃す
        const cols = @max(1, @ceil(width + dx - 1e-6));
        const rows = @max(1, @ceil(height + dy - 1e-6));
        if (!(cols <= max_cells and rows <= max_cells)) return error.TooLarge;

        const iw: f64 = @floatFromInt(image.width);
        const ih: f64 = @floatFromInt(image.height);
        const fx: f64 = @floatFromInt(c.x);
        const fy: f64 = @floatFromInt(c.y);
        return .{
            .serial = image.serial,
            .id = c.placement,
            .line = @intCast(context.base + context.cursor.row),
            .col = context.cursor.col,
            .rows = @intFromFloat(rows),
            .cols = @intFromFloat(cols),
            .offset = .{ @floatCast(dx), @floatCast(dy) },
            .size = .{ @floatCast(width), @floatCast(height) },
            .uv0 = .{ @floatCast(fx / iw), @floatCast(fy / ih) },
            .uv1 = .{ @floatCast((fx + fw) / iw), @floatCast((fy + fh) / ih) },
            .z = c.z,
        };
    }

    // ---- 消す ----

    const Eraser = struct {
        c: Command,
        layer: *const Layer,
        kind: u8,
        base: i64,
        rows: u16,
        cursor: core.Pos,

        pub fn matches(self: Eraser, p: Placement) bool {
            const c = self.c;
            const line = self.base + self.cursor.row;
            // 位置の指定は1から数える
            const at_line = self.base + c.y - 1;
            const at_col = c.x -% 1;
            return switch (self.kind) {
                'a' => p.line + p.rows - p.cut_bottom > self.base and p.line + p.cut_top < self.base + self.rows,
                'i' => self.imageId(p) == c.id and (c.placement == 0 or c.placement == p.id),
                'n' => if (self.layer.findNumber(c.number)) |image|
                    image.serial == p.serial and (c.placement == 0 or c.placement == p.id)
                else
                    false,
                'c' => p.covers(line, self.cursor.col),
                'p' => p.covers(at_line, at_col),
                'q' => p.covers(at_line, at_col) and p.z == c.z,
                'r' => self.imageId(p) >= c.x and self.imageId(p) <= c.y,
                'x' => at_col >= p.col and at_col < p.col + p.cols,
                'y' => at_line >= p.line + p.cut_top and at_line < p.line + p.rows - p.cut_bottom,
                'z' => p.z == c.z,
                else => false,
            };
        }

        fn imageId(self: Eraser, p: Placement) u32 {
            return self.layer.bySerial(p.serial).?.id;
        }
    };

    fn erase(c: Command, context: Context) void {
        const kind = std.ascii.toLower(c.delete);
        // 大文字なら、画像のデータも消す
        const free = c.delete != kind;
        if ((kind == 'i' and c.id == 0) or (kind == 'n' and c.number == 0)) return;
        const layer = context.layer;
        const numbered: u32 = if (kind == 'n') (if (layer.findNumber(c.number)) |image| image.id else 0) else 0;
        // 文字を目印にするものは画面に位置を持たないので、番号の指定でだけ消える
        for (layer.images.items) |image| if (switch (kind) {
            'i' => image.id == c.id,
            'n' => image.id == numbered,
            'r' => image.id >= c.x and image.id <= c.y,
            else => false,
        }) layer.removeVirtuals(image.serial, if (kind == 'r') 0 else c.placement);
        layer.removeWhere(Eraser{
            .c = c,
            .layer = layer,
            .kind = kind,
            .base = @intCast(context.base),
            .rows = context.size.rows,
            .cursor = context.cursor,
        }, free);
        if (free) switch (kind) {
            'i' => layer.removeUnplaced(c.id, c.id),
            'n' => layer.removeUnplaced(numbered, numbered),
            'r' => layer.removeUnplaced(c.x, c.y),
            else => {},
        };
    }

    // ---- 返事 ----

    /// `a=q,e=…` への返事。書かれた項目のうち、対応しているものだけを並べる。e がなければ、その操作に対応していない
    fn describeFeature(self: *Kitty, c: Command) Outcome {
        var buf: [200]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        features(c, &w) catch unreachable; // 項目は16個まで、どれも14バイト以内
        return self.reply(c, w.buffered(), "OK");
    }

    fn features(c: Command, w: *std.Io.Writer) !void {
        const transmits = c.feature == 't' or c.feature == 'T' or c.feature == 'q';
        const displays = c.feature == 'T' or c.feature == 'p';
        const deletes = c.feature == 'd';
        if (!transmits and !displays and !deletes) return;
        try w.print(",e={c}", .{c.feature});
        if (transmits) {
            if (c.format == 24 or c.format == 100) try w.print(",f={d}", .{c.format});
            if (c.compression == 'z') try w.writeAll(",o=z");
            if (c.more) try w.writeAll(",m=1");
            inline for (.{ .{ 's', "width" }, .{ 'v', "height" } }) |k| {
                if (@field(c, k[1]) != 0) try w.print(",{c}={d}", .{ k[0], @field(c, k[1]) });
            }
        }
        if (displays) {
            if (c.virtual) try w.writeAll(",U=1");
            if (c.keep_cursor) try w.writeAll(",C=1");
            inline for (.{ .{ 'w', "w" }, .{ 'h', "h" }, .{ 'X', "cell_x" }, .{ 'Y', "cell_y" }, .{ 'c', "cols" }, .{ 'r', "rows" } }) |k| {
                if (@field(c, k[1]) != 0) try w.print(",{c}={d}", .{ k[0], @field(c, k[1]) });
            }
        }
        if (deletes and c.delete != 'a' and std.mem.indexOfScalar(u8, "aincpqrxyz", std.ascii.toLower(c.delete)) != null) {
            try w.print(",d={c}", .{c.delete});
        }
        if (displays or deletes) {
            if (c.x != 0) try w.print(",x={d}", .{c.x});
            if (c.y != 0) try w.print(",y={d}", .{c.y});
            if (c.z != 0) try w.print(",z={d}", .{c.z});
        }
    }

    fn respond(self: *Kitty, c: Command, failure: ?Failure) Outcome {
        if (c.quiet == 1 and failure == null) return .{};
        return self.reply(c, "", if (failure) |err| describe(err) else "OK");
    }

    fn reply(self: *Kitty, c: Command, extra: []const u8, message: []const u8) Outcome {
        // 番号のない命令には、返事をしない決まり
        if (c.id == 0 and c.number == 0) return .{};
        if (c.quiet >= 2) return .{};
        var w: std.Io.Writer = .fixed(&self.reply_buf);
        w.writeAll("\x1b_G") catch unreachable;
        if (c.id != 0) w.print("i={d}", .{c.id}) catch unreachable;
        if (c.number != 0) w.print("{s}I={d}", .{ if (c.id != 0) "," else "", c.number }) catch unreachable;
        if (c.placement != 0) w.print(",p={d}", .{c.placement}) catch unreachable;
        w.print("{s};{s}\x1b\\", .{ extra, message }) catch unreachable;
        return .{ .reply = w.buffered() };
    }
};
