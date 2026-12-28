//! シェル1つ分。擬似端末、VT コア、画面の中身をつなぐ。

const std = @import("std");
const Allocator = std.mem.Allocator;
const pty = @import("../pty/pty.zig");
const core = @import("../vt/core.zig");
const Grid = @import("../vt/grid.zig").Grid;
const key_encoder = @import("../vt/key_encoder.zig");
const Chord = @import("keymap.zig").Chord;

pub const Options = struct {
    size: pty.Size,
    scrollback: usize,
    command: *const pty.Command,
    env: *const std.process.Environ.Map,
    wake: pty.Wake,
    fg: [3]u8,
    bg: [3]u8,
};

pub const Pane = struct {
    gpa: Allocator,
    shell: *pty.Pty,
    vt: core.VtCore,
    grid: Grid,
    size: pty.Size,
    /// 履歴を見ているとき、一番上に見せる行の番号。null なら最新に追従する
    top: ?u64 = null,
    cursor_shape: ?core.CursorShape = null,
    title: std.ArrayList(u8) = .empty,
    title_changed: bool = false,
    bell: bool = false,
    /// 描き直しが必要
    dirty: bool = true,

    const max_title = 256;

    pub fn create(gpa: Allocator, io: std.Io, options: Options) pty.StartError!*Pane {
        const self = try gpa.create(Pane);
        errdefer gpa.destroy(self);
        const size: core.Size = .{ .cols = options.size.cols, .rows = options.size.rows };
        self.* = .{
            .gpa = gpa,
            .shell = undefined,
            .vt = .init(gpa, .{ .size = size }, .{ .context = self, .send = receive }),
            .grid = undefined,
            .size = options.size,
        };
        errdefer self.vt.deinit();
        self.vt.setCellPixels(options.size.cell_width, options.size.cell_height);
        self.vt.setDefaultColors(options.fg, options.bg);
        self.grid = try .init(gpa, size, options.scrollback);
        errdefer self.grid.deinit();
        self.shell = try .start(gpa, io, .{ .command = options.command, .env = options.env, .size = options.size }, options.wake);
        return self;
    }

    pub fn destroy(self: *Pane) void {
        self.shell.destroy();
        self.vt.deinit();
        self.grid.deinit();
        self.title.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Pane = @ptrCast(@alignCast(context));
        self.grid.apply(event);
        switch (event) {
            .reply => |bytes| self.shell.write(bytes) catch {},
            .bell => self.bell = true,
            .prop => |prop| switch (prop) {
                .title => |text| self.setTitle(text),
                .cursor_shape => |shape| self.cursor_shape = shape,
                .alt_screen => self.top = null,
                else => {},
            },
            else => {},
        }
    }

    fn setTitle(self: *Pane, text: []const u8) void {
        self.title.clearRetainingCapacity();
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepointSlice()) |bytes| {
            if (self.title.items.len + bytes.len > max_title) break;
            switch (std.unicode.utf8Decode(bytes) catch continue) {
                // 制御文字と、並び順を変えて別の名前に見せる文字
                0...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0xFEFF => {},
                else => self.title.appendSlice(self.gpa, bytes) catch break,
            }
        }
        self.title_changed = true;
    }

    /// 届いた出力を最大 limit バイト反映する。まだ残っていそうなら true
    pub fn pump(self: *Pane, limit: usize) bool {
        var buf: [32 * 1024]u8 = undefined;
        var done: usize = 0;
        while (done < limit) {
            const n = self.shell.read(&buf);
            if (n == 0) return false;
            self.vt.write(buf[0..n]);
            self.dirty = true;
            done += n;
        }
        return true;
    }

    pub fn resize(self: *Pane, size: pty.Size) void {
        if (std.meta.eql(size, self.size)) return;
        self.size = size;
        self.vt.setCellPixels(size.cell_width, size.cell_height);
        self.vt.resize(.{ .cols = size.cols, .rows = size.rows });
        self.shell.resize(size);
        self.dirty = true;
    }

    pub fn sendKey(self: *Pane, chord: Chord) void {
        var buf: [key_encoder.max_len]u8 = undefined;
        const bytes = key_encoder.encode(chord, self.vt.modes(), &buf);
        if (bytes.len > 0) self.send(bytes);
    }

    /// 打ったものが見えるように、履歴から戻る
    pub fn send(self: *Pane, bytes: []const u8) void {
        if (self.top != null) self.scrollTo(null);
        self.shell.write(bytes) catch {};
    }

    pub fn paste(self: *Pane, text: []const u8) void {
        const bytes = key_encoder.pasteAlloc(self.gpa, text, self.vt.modes().bracketed_paste) catch return;
        defer self.gpa.free(bytes);
        self.send(bytes);
    }

    pub fn setFocus(self: *Pane, focused: bool) void {
        self.dirty = true;
        if (self.vt.modes().focus_report) self.shell.write(if (focused) "\x1b[I" else "\x1b[O") catch {};
    }

    /// 一番上に見えている行の番号
    pub fn visibleTop(self: *const Pane) u64 {
        const first = self.grid.firstVisible();
        const top = self.top orelse return first;
        return @min(first, @max(top, self.grid.oldest())); // 古い行は履歴から消えていく
    }

    /// 負なら古いほうへ
    pub fn scroll(self: *Pane, lines: i64) void {
        const top = self.visibleTop();
        self.scrollTo(if (lines < 0) top -| @abs(lines) else top +| @abs(lines));
    }

    pub fn scrollTo(self: *Pane, target: ?u64) void {
        const first = self.grid.firstVisible();
        const top = @max(target orelse first, self.grid.oldest());
        self.top = if (top >= first) null else top;
        self.dirty = true;
    }

    /// ホイール。上へ回すと正
    pub fn wheel(self: *Pane, lines: i32) void {
        const modes = self.vt.modes();
        if (!modes.alt_screen) return self.scroll(-@as(i64, lines));
        if (!modes.alternate_scroll) return;
        for (0..@min(@abs(lines), 100)) |_| self.sendKey(.{ .key = .{ .named = if (lines > 0) .up else .down } });
    }
};
