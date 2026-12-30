//! シェル1つ分。擬似端末、VT コア、画面の中身をつなぐ。

const std = @import("std");
const schemes = @import("schemes.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const pty = @import("../pty/pty.zig");
const core = @import("../vt/core.zig");
const Grid = @import("../vt/grid.zig").Grid;
const width = @import("../vt/width.zig");
const key_encoder = @import("../vt/key_encoder.zig");
const Images = @import("../gfx/images.zig").Images;
const mouse_encoder = @import("../vt/mouse_encoder.zig");
const cwd_mod = @import("cwd.zig");
const Chord = @import("keymap.zig").Chord;
const selection_mod = @import("selection.zig");
const Selection = selection_mod.Selection;
const skk_engine = @import("../skk/engine.zig");
const Composer = @import("composer.zig").Composer;
const Place = @import("../vt/grid.zig").Place;

pub const Options = struct {
    size: pty.Size,
    scrollback: usize,
    /// 曖昧幅の文字を2セルにするか
    ambiguous_wide: bool = false,
    command: *const pty.Command,
    env: *const std.process.Environ.Map,
    /// 始める作業フォルダ。null なら oretty と同じ
    cwd: ?[]const u8 = null,
    /// この機械の名前。Pane より長く残すこと
    host: []const u8,
    wake: pty.Wake,
    colors: schemes.Scheme,
    /// Pane より長く、同じ場所に置いておくこと
    skk: *const skk_engine.Env,
};

pub const Pane = struct {
    gpa: Allocator,
    shell: *pty.Pty,
    vt: core.VtCore,
    grid: Grid,
    images: Images,
    size: pty.Size,
    width: width.Fn,
    skk: Composer,
    /// 履歴を見ているとき、一番上に見せる行の番号。null なら最新に追従する
    top: ?u64 = null,
    /// コピーモードの間、出力が届いても見ている所を動かさない
    held: bool = false,
    cursor_shape: ?core.CursorShape = null,
    selection: ?Selection = null,
    /// アプリに押したと伝えたボタン。離すまで、操作はアプリのもの
    reported: mouse_encoder.Button = .none,
    last_report: core.Pos = .{},
    title: std.ArrayList(u8) = .empty,
    title_changed: bool = false,
    /// アプリが積んだ題名。新しいものが後ろ
    titles: std.ArrayList([]u8) = .empty,
    /// シェルが知らせてきた、この機械の作業フォルダ
    cwd: ?[]u8 = null,
    host: []const u8,
    /// シェルがほかの機械にいるなら、その名前（SSH の先）
    remote: ?[]u8 = null,
    /// cwd か remote が変わった
    moved: bool = false,
    bell: bool = false,
    /// アプリがクリップボードに入れてほしいもの。文字は、受け取った側が解放する
    clipboard: ?Clipboard = null,
    /// 描き直しが必要
    dirty: bool = true,

    pub const Clipboard = union(enum) { text: []u8, unreadable, too_long };
    pub const max_title = 256;
    const max_titles = 16;

    pub fn create(gpa: Allocator, io: std.Io, options: Options) pty.StartError!*Pane {
        const self = try gpa.create(Pane);
        errdefer gpa.destroy(self);
        const size: core.Size = .{ .cols = options.size.cols, .rows = options.size.rows };
        const width_of = width.of(options.ambiguous_wide);
        self.* = .{
            .gpa = gpa,
            .shell = undefined,
            .width = width_of,
            .vt = .init(gpa, .{ .size = size, .width = width_of, .lone_mark_cell = builtin.os.tag == .windows }, .{ .context = self, .send = receive }),
            .grid = undefined,
            .images = .init(gpa),
            .size = options.size,
            .skk = .init(gpa, options.skk),
            .host = options.host,
        };
        errdefer self.vt.deinit();
        self.vt.setCellPixels(options.size.cell_width, options.size.cell_height);
        self.vt.setDefaultColors(options.colors.foreground, options.colors.background, options.colors.ansi);
        self.grid = try .init(gpa, size, options.scrollback);
        errdefer self.grid.deinit();
        // シェルが知らせてくるまでは、始めた所にいるとみなす
        if (options.cwd) |path| self.cwd = gpa.dupe(u8, path) catch null;
        errdefer if (self.cwd) |path| gpa.free(path);
        self.shell = try .start(gpa, io, .{ .command = options.command, .env = options.env, .cwd = options.cwd, .size = options.size, .ambiguous_wide = options.ambiguous_wide }, options.wake);
        return self;
    }

    pub fn destroy(self: *Pane) void {
        self.shell.destroy();
        self.skk.deinit();
        self.vt.deinit();
        self.images.deinit();
        self.grid.deinit();
        self.title.deinit(self.gpa);
        for (self.titles.items) |old| self.gpa.free(old);
        self.titles.deinit(self.gpa);
        if (self.cwd) |path| self.gpa.free(path);
        if (self.remote) |name| self.gpa.free(name);
        self.setClipboard(null);
        self.gpa.destroy(self);
    }

    fn receive(context: *anyopaque, event: core.Event) void {
        const self: *Pane = @ptrCast(@alignCast(context));
        self.images.applyTo(&self.grid, event);
        switch (event) {
            .resize => if (self.top) |top| {
                // 見ていた行を、並べ直した後も一番上に見せる
                self.top = if (self.grid.follow(.{ .line = top, .col = 0 })) |place| place.line else null;
            },
            .reply => |bytes| self.shell.write(bytes) catch {},
            .bell => self.bell = true,
            .clipboard => |encoded| self.setClipboard(if (decodeClipboard(self.gpa, encoded)) |text| .{ .text = text } else .unreadable),
            .clipboard_too_long => self.setClipboard(.too_long),
            // ほかの機械のものなら、手元で最後にいた所を残す
            .cwd => |reported| {
                if (cwd_mod.parse(self.gpa, reported, self.host)) |path| {
                    if (self.cwd) |old| self.gpa.free(old);
                    self.cwd = path;
                }
                const remote: ?[]u8 = switch (cwd_mod.origin(reported, self.host)) {
                    .unknown => return,
                    .local => null,
                    .remote => |name| self.gpa.dupe(u8, name) catch null,
                };
                if (self.remote) |old| self.gpa.free(old);
                self.remote = remote;
                self.moved = true;
            },
            .prop => |prop| switch (prop) {
                .title => |text| self.setTitle(text),
                .title_push => self.pushTitle(),
                .title_pop => self.popTitle(),
                .cursor_shape => |shape| self.cursor_shape = shape,
                .alt_screen => self.top = null,
                else => {},
            },
            else => {},
        }
    }

    fn setClipboard(self: *Pane, new: ?Clipboard) void {
        if (self.clipboard) |old| switch (old) {
            .text => |text| self.gpa.free(text),
            else => {},
        };
        self.clipboard = new;
    }

    /// 文字として読めなければ null。改行は LF にそろえる
    fn decodeClipboard(gpa: Allocator, encoded: []const u8) ?[]u8 {
        // 末尾の = を付けないアプリもある
        const body = std.mem.trimEnd(u8, encoded, "=");
        const decoder = std.base64.standard_no_pad.Decoder;
        const buf = gpa.alloc(u8, decoder.calcSizeForSlice(body) catch return null) catch return null;
        defer gpa.free(buf);
        decoder.decode(buf, body) catch return null;
        if (std.mem.indexOfScalar(u8, buf, 0) != null or !std.unicode.utf8ValidateSlice(buf)) return null;
        return std.mem.replaceOwned(u8, gpa, buf, "\r\n", "\n") catch null;
    }

    test decodeClipboard {
        const testing = std.testing;
        for ([_][2][]const u8{ .{ "5ryi5a2X", "漢字" }, .{ "YQ==", "a" }, .{ "YQ", "a" }, .{ "YQ0KYg==", "a\nb" } }) |case| {
            const text = decodeClipboard(testing.allocator, case[0]).?;
            defer testing.allocator.free(text);
            try testing.expectEqualStrings(case[1], text);
        }
        // Base64 でない、UTF-8 でない、NUL を含む
        for ([_][]const u8{ "a", "Y Q=", "!", "/w==", "YQBi" }) |bad| try testing.expectEqual(null, decodeClipboard(testing.allocator, bad));
    }

    fn sendReply(context: *anyopaque, text: []const u8) void {
        const self: *Pane = @ptrCast(@alignCast(context));
        self.shell.write(text) catch {};
    }

    fn setTitle(self: *Pane, text: []const u8) void {
        cleanTitle(self.gpa, &self.title, text);
        self.title_changed = true;
    }

    /// 積みすぎたら、古いものから捨てる
    fn pushTitle(self: *Pane) void {
        if (self.titles.items.len == max_titles) self.gpa.free(self.titles.orderedRemove(0));
        const copy = self.gpa.dupe(u8, self.title.items) catch return;
        self.titles.append(self.gpa, copy) catch self.gpa.free(copy);
    }

    fn popTitle(self: *Pane) void {
        const old = self.titles.pop() orelse return;
        defer self.gpa.free(old);
        self.setTitle(old);
    }

    test popTitle {
        const testing = std.testing;
        var self: Pane = undefined;
        self.gpa = testing.allocator;
        self.title = .empty;
        self.titles = .empty;
        defer self.title.deinit(self.gpa);
        defer self.titles.deinit(self.gpa);
        self.pushTitle(); // まだ題名がない
        self.setTitle("shell");
        self.pushTitle();
        self.setTitle("vim");
        self.popTitle();
        try testing.expectEqualStrings("shell", self.title.items);
        self.popTitle();
        try testing.expectEqualStrings("", self.title.items);
        self.setTitle("a");
        self.popTitle(); // 積んでいなければ、そのまま
        try testing.expectEqualStrings("a", self.title.items);
        for (0..max_titles + 5) |_| self.pushTitle();
        try testing.expectEqual(max_titles, self.titles.items.len);
        for (0..max_titles) |_| self.popTitle();
    }

    /// タブ名に使える文字だけを、out に入れる
    pub fn cleanTitle(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) void {
        out.clearRetainingCapacity();
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepointSlice()) |bytes| {
            if (out.items.len + bytes.len > max_title) break;
            switch (std.unicode.utf8Decode(bytes) catch continue) {
                // 制御文字と、並び順を変えて別の名前に見せる文字
                0...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0xFEFF => {},
                else => out.appendSlice(gpa, bytes) catch break,
            }
        }
    }

    /// 届いた出力を最大 limit バイト反映する。まだ残っていそうなら true
    pub fn pump(self: *Pane, limit: usize) bool {
        var buf: [32 * 1024]u8 = undefined;
        var done: usize = 0;
        while (done < limit) {
            const n = self.shell.read(&buf);
            if (n == 0) return false;
            self.images.write(&self.vt, &self.grid, buf[0..n], .{ self.size.cell_width, self.size.cell_height }, .{
                .context = self,
                .send = sendReply,
            });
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
        self.top = if (top < first) top else if (self.held) first else null;
        self.dirty = true;
    }

    pub fn hold(self: *Pane, held: bool) void {
        self.held = held;
        self.scrollTo(self.top);
    }

    // ---- 選択。コピーモードだけが使う ----

    pub fn clearSelection(self: *Pane) void {
        const s = self.selection orelse return;
        s.deinit(&self.grid);
        self.selection = null;
        self.dirty = true;
    }

    pub fn select(self: *Pane, place: Place, unit: selection_mod.Unit) void {
        self.clearSelection();
        self.selection = Selection.init(&self.grid, place, unit) catch null;
        self.dirty = true;
    }

    pub fn extendSelection(self: *Pane, place: Place) void {
        if (self.selection) |*s| s.extend(&self.grid, place) catch {};
        self.dirty = true;
    }

    pub fn selectedRange(self: *const Pane) ?selection_mod.Range {
        return if (self.selection) |*s| s.range(&self.grid) else null;
    }

    /// 選んだ文字。なければ null。呼び出し側が解放する
    pub fn selectedText(self: *Pane) ?[]u8 {
        const r = self.selectedRange() orelse return null;
        return selection_mod.textAlloc(&self.grid, self.gpa, r) catch null;
    }

    // ---- マウス ----

    /// アプリがマウスの操作を求めていれば送り、true を返す
    pub fn reportMouse(self: *Pane, event: mouse_encoder.Event) bool {
        const modes = self.vt.modes();
        if (modes.mouse == .none) {
            self.reported = .none;
            return false;
        }
        if (event.kind == .move and std.meta.eql(event.pos, self.last_report)) return true;
        self.last_report = event.pos;
        var buf: [mouse_encoder.max_len]u8 = undefined;
        const bytes = mouse_encoder.encode(event, modes, &buf);
        if (bytes.len > 0) self.shell.write(bytes) catch {};
        return true;
    }

    /// ホイール。上へ回すと正
    pub fn wheel(self: *Pane, lines: i32) void {
        const modes = self.vt.modes();
        if (!modes.alt_screen) return self.scroll(-@as(i64, lines));
        if (!modes.alternate_scroll) return;
        for (0..@min(@abs(lines), 100)) |_| self.sendKey(.{ .key = .{ .named = if (lines > 0) .up else .down } });
    }
};
