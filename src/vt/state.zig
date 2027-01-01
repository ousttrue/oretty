//! 制御列の意味を扱う。カーソル、スクロール範囲、モード、文字集合を持ち、変化を Sink に送る。
//!
//! 守ること: カーソルは常に画面内にある。動かすのは moveTo と、文字を置く処理だけ。
//! ECMA-48 と xterm の制御列の文書に従う。左右の余白（DECLRMM）と倍幅の行には対応しない。

const std = @import("std");
const palette = @import("palette.zig");
const Palette = palette.Palette;
const core = @import("core.zig");
const parser = @import("parser.zig");
const links = @import("links.zig");
const Csi = parser.Csi;
const Pos = core.Pos;
const Rect = core.Rect;

/// 1セルに重ねる文字の上限。超えた結合文字は捨てる
pub const max_cluster = 8;
const max_title = 4096;

const Charset = enum { ascii, uk, dec_graphics };

const Charsets = struct {
    g: [4]Charset = @splat(.ascii),
    active: u1 = 0,
};

/// DECSC で保存するもの
const Saved = struct {
    cursor: Pos = .{},
    pending_wrap: bool = false,
    pen: core.Pen = .{},
    charsets: Charsets = .{},
    origin: bool = false,
};

pub const State = struct {
    sink: core.Sink,
    width: *const fn (u21) u2,
    lone_mark_cell: bool,
    size: core.Size,

    cursor: Pos = .{},
    /// 行末に文字を置いた直後。次の文字で折り返す
    pending_wrap: bool = false,
    /// スクロール範囲。bottom は含まない。常に top + 2 <= bottom か、画面全体
    top: u16 = 0,
    bottom: u16,
    tabs: Tabs = default_tabs,
    pen: core.Pen = .{},
    charsets: Charsets = .{},
    modes: core.Modes = .{},
    cursor_shape: ?core.CursorShape = null,
    saved_primary: Saved = .{},
    saved_alternate: Saved = .{},

    /// 最後に置いた文字。結合文字と REP に使う
    cluster: [max_cluster]u21 = undefined,
    /// 0 なら、続けられる文字がない
    cluster_len: usize = 0,
    cluster_pos: Pos = .{},
    cluster_width: u2 = 0,

    cell_pixels: ?[2]u16 = null,
    /// 画面ごとに持つので、代替画面のまま落ちたアプリの設定は、通常画面に残らない
    kitty_primary: KittyStack = .{},
    kitty_alternate: KittyStack = .{},
    palette: Palette = .{},

    /// アプリが重ねた設定。対応するフラグは1つだけなので、ビットの並びで持つ。一番下のビットが今の設定
    const KittyStack = struct {
        bits: u16 = 0,
        len: u8 = 0,

        fn current(self: KittyStack) bool {
            return self.bits & 1 != 0;
        }

        /// あふれたら一番古いものを捨てる
        fn push(self: *KittyStack, on: bool) void {
            self.bits = self.bits << 1 | @intFromBool(on);
            self.len = @min(self.len + 1, 16);
        }

        fn pop(self: *KittyStack, n: u16) void {
            if (n >= self.len) self.* = .{} else {
                self.bits >>= @intCast(n);
                self.len -= @intCast(n);
            }
        }

        fn set(self: *KittyStack, on: bool) void {
            if (self.len == 0) return self.push(on);
            self.bits = self.bits & ~@as(u16, 1) | @intFromBool(on);
        }
    };

    const Tabs = std.StaticBitSet(core.max_size);
    const default_tabs: Tabs = blk: {
        @setEvalBranchQuota(100_000);
        var tabs: Tabs = .empty;
        var col: usize = 8;
        while (col < core.max_size) : (col += 8) tabs.set(col);
        break :blk tabs;
    };

    pub fn init(options: core.Options, sink: core.Sink) State {
        const size = clampSize(options.size);
        return .{ .sink = sink, .width = options.width, .lone_mark_cell = options.lone_mark_cell, .size = size, .bottom = size.rows };
    }

    fn clampSize(size: core.Size) core.Size {
        return .{
            .cols = std.math.clamp(size.cols, 1, core.max_size),
            .rows = std.math.clamp(size.rows, 1, core.max_size),
        };
    }

    pub fn resize(self: *State, requested: core.Size) void {
        const size = clampSize(requested);
        if (std.meta.eql(size, self.size)) return;

        const alt = self.modes.alt_screen;
        // 代替画面の間は、戻るときのカーソルが保存してある
        var moved: core.Reflowed = if (alt) .{
            .pos = self.saved_primary.cursor,
            .pending_wrap = self.saved_primary.pending_wrap,
            .saved = self.saved_primary.cursor,
        } else .{ .pos = self.cursor, .pending_wrap = self.pending_wrap, .saved = self.saved_primary.cursor };
        // 前の大きさの中に収めてから渡す
        for ([_]*Pos{ &moved.pos, &moved.saved }) |p| {
            p.* = .{ .row = @min(p.row, self.size.rows - 1), .col = @min(p.col, self.size.cols - 1) };
        }

        // 並べ直さない画面では、カーソルのある行が残るように、はみ出す分を上へ送る
        const up_active = (self.cursor.row + 1) -| size.rows;
        const up_primary = (moved.pos.row + 1) -| size.rows;
        const old = self.size;
        self.size = size;
        self.top = 0;
        self.bottom = size.rows;
        self.cluster_len = 0;
        // 受け手が途中でカーソルを読んでも、画面内にあるように
        if (self.pending_wrap and size.cols > old.cols) self.cursor.col += 1;
        self.cursor = .{ .row = self.cursor.row - up_active, .col = @min(self.cursor.col, size.cols - 1) };
        self.saved().cursor.row -|= up_active;
        if (alt) self.saved_primary.cursor.row -|= up_primary;
        self.pending_wrap = false;
        self.emit(.{ .resize = .{
            .size = size,
            .up_primary = up_primary,
            .up_alternate = if (alt) up_active else 0,
            .cursor = &moved,
        } });
        if (!moved.done) return;
        const pos: Pos = .{ .row = @min(moved.pos.row, size.rows - 1), .col = @min(moved.pos.col, size.cols - 1) };
        const pending = moved.pending_wrap and pos.col == size.cols - 1;
        self.saved_primary.cursor = if (alt) pos else .{
            .row = @min(moved.saved.row, size.rows - 1),
            .col = @min(moved.saved.col, size.cols - 1),
        };
        if (alt) {
            self.saved_primary.pending_wrap = pending;
        } else {
            self.cursor = pos;
            self.pending_wrap = pending;
        }
    }

    fn emit(self: *State, event: core.Event) void {
        self.sink.send(self.sink.context, event);
    }

    fn reply(self: *State, comptime fmt: []const u8, args: anytype) void {
        var buf: [128]u8 = undefined;
        // 数だけを埋め込むので、必ず収まる
        self.emit(.{ .reply = std.fmt.bufPrint(&buf, fmt, args) catch unreachable });
    }

    // ---- parser から呼ばれる ----

    pub fn print(self: *State, c: u21) void {
        const mapped = switch (self.charsets.g[self.charsets.active]) {
            .ascii => c,
            .uk => if (c == '#') '£' else c,
            .dec_graphics => if (c >= 0x60 and c <= 0x7E) dec_graphics[c - 0x60] else c,
        };
        self.place(mapped);
    }

    pub fn control(self: *State, c: u8) void {
        switch (c) {
            0x07 => return self.emit(.bell),
            0x0E => self.charsets.active = 1,
            0x0F => self.charsets.active = 0,
            0x08 => self.moveTo(self.cursor.row, self.cursor.col -| 1),
            0x09 => self.tabForward(1),
            0x0A, 0x0B, 0x0C => {
                self.lineFeed(false);
                if (self.modes.newline) self.moveTo(self.cursor.row, 0);
            },
            0x0D => self.moveTo(self.cursor.row, 0),
            else => return,
        }
        self.cluster_len = 0;
    }

    pub fn escape(self: *State, e: parser.Escape) void {
        self.cluster_len = 0;
        if (e.intermediates.len == 1) {
            switch (e.intermediates[0]) {
                '(', ')', '*', '+' => |g| self.charsets.g[g - '('] = switch (e.final) {
                    '0' => .dec_graphics,
                    'A' => .uk,
                    else => .ascii,
                },
                '#' => if (e.final == '8') self.alignmentTest(),
                else => {},
            }
            return;
        }
        if (e.intermediates.len != 0) return;
        switch (e.final) {
            '7' => self.saveCursor(),
            '8' => self.restoreCursor(),
            '=' => self.modes.app_keypad = true,
            '>' => self.modes.app_keypad = false,
            'D' => self.lineFeed(false),
            'E' => {
                self.lineFeed(false);
                self.moveTo(self.cursor.row, 0);
            },
            'H' => self.tabs.set(self.cursor.col),
            'M' => self.reverseLineFeed(),
            'c' => self.hardReset(),
            else => {},
        }
    }

    pub fn csi(self: *State, s: Csi) void {
        if (s.intermediates.len == 0) switch (s.marker) {
            // 色を変えても、結合文字は前の文字に付く
            0 => if (s.final == 'm') return self.sgr(s.params) else if (s.final == 'b') return self.repeat(s.count(0)),
            '?' => switch (s.final) {
                'h', 'l' => {
                    self.cluster_len = 0;
                    for (s.params) |p| if (p.value) |v| self.setPrivateMode(v, s.final == 'h');
                    return;
                },
                'n' => if (s.arg(0, 0) == 6) {
                    const pos = self.reportedCursor();
                    self.reply("\x1b[?{d};{d}R", .{ pos.row + 1, pos.col + 1 });
                    return;
                },
                'J' => return self.eraseDisplay(s.arg(0, 0), true),
                'K' => return self.eraseLine(s.arg(0, 0), true),
                'u' => {},
                else => return,
            },
            '<', '=' => if (s.final != 'u') return,
            '>' => switch (s.final) {
                'c' => return self.reply("\x1b[>1;400;0c", .{}),
                'q' => return self.reply("\x1bP>|oretty\x1b\\", .{}),
                'u' => {},
                else => return,
            },
            else => return,
        };
        if (s.intermediates.len == 0 and s.final == 'u' and s.marker != 0) return self.kittyKeys(s);
        if (s.intermediates.len == 1) return self.csiIntermediate(s);
        if (s.intermediates.len != 0 or s.marker != 0) return;
        self.cluster_len = 0;

        const row = self.cursor.row;
        const col = self.cursor.col;
        const n = s.count(0);
        switch (s.final) {
            '@' => self.shiftCells(-@as(i32, n)),
            'P' => self.shiftCells(n),
            'A', 'k' => self.moveTo(self.rowUp(n), col),
            'B', 'e' => self.moveTo(self.rowDown(n), col),
            'C', 'a' => self.moveTo(row, col +| n),
            'D', 'j' => self.moveTo(row, col -| n),
            'E' => self.moveTo(self.rowDown(n), 0),
            'F' => self.moveTo(self.rowUp(n), 0),
            'G', '`' => self.moveTo(row, n - 1),
            'H', 'f' => self.moveAddressed(n - 1, s.count(1) - 1),
            'd' => self.moveAddressed(n - 1, col),
            'I' => self.tabForward(n),
            'Z' => self.tabBackward(n),
            'J' => self.eraseDisplay(s.arg(0, 0), false),
            'K' => self.eraseLine(s.arg(0, 0), false),
            'X' => {
                self.pending_wrap = false;
                self.erase(.{ .top = row, .left = col, .bottom = row + 1, .right = @min(col +| n, self.size.cols) }, false);
            },
            'L', 'M' => if (row >= self.top and row < self.bottom) {
                self.scrollRows(row, self.bottom, if (s.final == 'M') n else -@as(i32, n));
                self.moveTo(row, 0);
            },
            'S' => self.scrollRows(self.top, self.bottom, n),
            // 引数が複数あるものは、別の機能（マウスの強調表示）
            'T' => if (s.params.len <= 1) self.scrollRows(self.top, self.bottom, -@as(i32, n)),
            'c' => if (s.arg(0, 0) == 0) self.reply("\x1b[?62;22c", .{}),
            'g' => switch (s.arg(0, 0)) {
                0 => self.tabs.unset(col),
                3 => self.tabs = .empty,
                else => {},
            },
            'h', 'l' => for (s.params) |p| switch (p.value orelse continue) {
                4 => self.modes.insert = s.final == 'h',
                20 => self.modes.newline = s.final == 'h',
                else => {},
            },
            'n' => switch (s.arg(0, 0)) {
                5 => self.reply("\x1b[0n", .{}),
                6 => {
                    const pos = self.reportedCursor();
                    self.reply("\x1b[{d};{d}R", .{ pos.row + 1, pos.col + 1 });
                },
                else => {},
            },
            'r' => self.setMargins(n - 1, s.arg(1, 0)),
            's' => self.saveCursor(),
            'u' => self.restoreCursor(),
            't' => switch (s.arg(0, 0)) {
                // 2つ目は 0 が両方、1 がアイコン名、2 がウィンドウ。題名と同じく区別しない
                22 => if (s.arg(1, 0) <= 2) self.emit(.{ .prop = .title_push }),
                23 => if (s.arg(1, 0) <= 2) self.emit(.{ .prop = .title_pop }),
                else => |kind| self.reportSize(kind),
            },
            else => {},
        }
    }

    /// クリップボードに書く OSC 52 でなければ null
    fn clipboardData(body: []const u8) ?[]const u8 {
        const sep = std.mem.indexOfScalar(u8, body, ';') orelse return null;
        // 空は既定の場所。c はクリップボード、s は設定しだいで選ぶ場所。p（選択範囲）だけなら何もしない
        if (sep > 0 and std.mem.indexOfAny(u8, body[0..sep], "cs") == null) return null;
        const data64 = body[sep + 1 ..];
        // 問い合わせには答えない。中身が漏れるため
        return if (data64.len > 0 and data64[0] != '?') data64 else null;
    }

    /// head は、捨てる前に受け取った分
    pub fn oscTooLong(self: *State, head: []const u8) void {
        if (std.mem.startsWith(u8, head, "52;") and clipboardData(head[3..]) != null) self.emit(.clipboard_too_long);
    }

    pub fn osc(self: *State, data: []const u8) void {
        const end = std.mem.indexOfScalar(u8, data, ';') orelse data.len;
        const command = std.fmt.parseInt(u16, data[0..end], 10) catch return;
        // 引数がなくてもよいのは、色を元に戻すものだけ
        if (end == data.len and (command < 104 or command > 112)) return;
        const body = data[@min(end + 1, data.len)..];
        switch (command) {
            0, 1, 2 => if (body.len <= max_title and std.unicode.utf8ValidateSlice(body)) {
                self.emit(.{ .prop = .{ .title = body } });
            },
            7 => self.emit(.{ .cwd = .{ .url = body } }),
            // ほかの 9 は、通知や進み具合
            9 => if (std.mem.startsWith(u8, body, "9;")) self.emit(.{ .cwd = .{ .path = body[2..] } }),
            8 => {
                const sep = std.mem.indexOfScalar(u8, body, ';') orelse return;
                const url = body[sep + 1 ..];
                var pen = self.pen;
                pen.link = 0;
                // 開けないものは、ただの文字として扱う
                if (links.openable(url)) self.emit(.{ .link = .{ .url = url, .id = &pen.link } });
                self.setPen(pen);
            },
            4 => {
                var it = std.mem.splitScalar(u8, body, ';');
                // 短い問い合わせを並べて、長い返事を作らせない
                for (0..256) |_| {
                    const n = std.fmt.parseInt(u8, it.next() orelse return, 10) catch return;
                    self.changeColor(n, it.next() orelse return, "4;", n);
                }
            },
            // 続けて書くと、次の番号になる
            10...12 => {
                var it = std.mem.splitScalar(u8, body, ';');
                for (command..13) |n| self.changeColor(@intCast(n - 10 + Palette.foreground), it.next() orelse return, "", @intCast(n));
            },
            104 => {
                if (body.len == 0) return self.palette.resetIndexed();
                var it = std.mem.splitScalar(u8, body, ';');
                while (it.next()) |n| self.palette.changed[std.fmt.parseInt(u8, n, 10) catch continue] = null;
            },
            110...112 => self.palette.changed[command - 110 + Palette.foreground] = null,
            52 => {
                if (clipboardData(body)) |data64| self.emit(.{ .clipboard = data64 });
            },
            133 => {
                // 後ろに、終了コードなどの項目が付くことがある
                if (body.len == 0 or (body.len > 1 and body[1] != ';')) return;
                const part: core.PromptPart = switch (body[0]) {
                    // 続きの行のプロンプト（`> ` など）は、入力の途中
                    'A' => if (std.mem.indexOf(u8, body, ";k=s") != null) return else .prompt,
                    'B' => .input,
                    'C' => .output,
                    else => return,
                };
                self.emit(.{ .mark = .{ .row = self.cursor.row, .part = part } });
            },
            else => {},
        }
    }

    /// `?` なら今の色を答える。読めない色は無視する
    fn changeColor(self: *State, slot: Palette.Slot, text: []const u8, prefix: []const u8, n: u16) void {
        if (std.mem.eql(u8, text, "?")) {
            const c = self.palette.get(slot);
            self.reply("\x1b]{s}{d};rgb:{x:0>2}{x:0>2}/{x:0>2}{x:0>2}/{x:0>2}{x:0>2}\x1b\\", .{ prefix, n, c[0], c[0], c[1], c[1], c[2], c[2] });
        } else if (palette.parse(text)) |c| self.palette.changed[slot] = c;
    }

    pub fn dcs(self: *State, s: Csi, data: []const u8) void {
        if (s.final != 'q' or s.intermediates.len != 1) return;
        switch (s.intermediates[0]) {
            '$' => if (std.mem.eql(u8, data, "r")) {
                self.reply("\x1bP1$r{d};{d}r\x1b\\", .{ self.top + 1, self.bottom });
            } else if (std.mem.eql(u8, data, " q")) {
                self.reply("\x1bP1$r{d} q\x1b\\", .{self.cursorStyle()});
            } else self.reply("\x1bP0$r\x1b\\", .{}),
            '+' => self.reply("\x1bP0+r\x1b\\", .{}), // terminfo の問い合わせ
            else => {},
        }
    }

    // ---- 文字 ----

    fn place(self: *State, c: u21) void {
        const cols = self.size.cols;
        const w = self.width(c);
        if (w == 0) return self.combine(c);
        if (w > cols) return;

        if (self.pending_wrap or self.cursor.col + w > cols) {
            if (self.modes.autowrap) {
                self.lineFeed(true);
                self.cursor.col = 0;
            } else self.cursor.col = cols - w;
        }
        self.pending_wrap = false;
        if (self.modes.insert) self.shiftCells(-@as(i32, w));

        self.cluster[0] = c;
        self.cluster_len = 1;
        self.cluster_pos = self.cursor;
        self.cluster_width = w;
        self.putCluster();

        if (self.cursor.col + w >= cols) {
            self.cursor.col = cols - 1;
            self.pending_wrap = self.modes.autowrap;
        } else self.cursor.col += w;
    }

    fn combine(self: *State, c: u21) void {
        if (self.cluster_len == 0) {
            if (!self.lone_mark_cell or self.cursor.col != 0) return;
            self.place(' ');
        }
        if (self.cluster_len == max_cluster) return;
        self.cluster[self.cluster_len] = c;
        self.cluster_len += 1;
        self.putCluster();
    }

    fn putCluster(self: *State) void {
        self.emit(.{ .put = .{
            .pos = self.cluster_pos,
            .text = self.cluster[0..self.cluster_len],
            .width = self.cluster_width,
        } });
    }

    fn repeat(self: *State, n: u16) void {
        if (self.cluster_len == 0) return;
        const c = self.cluster[0];
        // 画面を埋める以上に繰り返しても、見た目は変わらない
        const limit = @as(u32, self.size.cols) * self.size.rows;
        for (0..@min(n, limit)) |_| self.place(c);
    }

    fn alignmentTest(self: *State) void {
        self.setMargins(0, 0);
        for (0..self.size.rows) |row| for (0..self.size.cols) |col| {
            self.emit(.{ .put = .{
                .pos = .{ .row = @intCast(row), .col = @intCast(col) },
                .text = &.{'E'},
                .width = 1,
            } });
        };
    }

    // ---- カーソル ----

    fn moveTo(self: *State, row: u16, col: u16) void {
        self.cursor = .{ .row = @min(row, self.size.rows - 1), .col = @min(col, self.size.cols - 1) };
        self.pending_wrap = false;
    }

    /// 番地を指定した移動。DECOM の間は、スクロール範囲の中で数える
    fn moveAddressed(self: *State, row: u16, col: u16) void {
        if (!self.modes.origin) return self.moveTo(row, col);
        self.moveTo(@min(self.top +| row, self.bottom - 1), col);
    }

    fn reportedCursor(self: *const State) Pos {
        if (!self.modes.origin) return self.cursor;
        return .{ .row = self.cursor.row -| self.top, .col = self.cursor.col };
    }

    /// 範囲の中から始めた移動は、範囲の端で止まる
    fn rowUp(self: *const State, n: u16) u16 {
        const limit = if (self.cursor.row >= self.top) self.top else 0;
        return @max(self.cursor.row -| n, limit);
    }

    fn rowDown(self: *const State, n: u16) u16 {
        const limit = if (self.cursor.row < self.bottom) self.bottom else self.size.rows;
        return @min(self.cursor.row +| n, limit - 1);
    }

    fn lineFeed(self: *State, wrapped: bool) void {
        self.emit(.{ .wrap = .{ .row = self.cursor.row, .on = wrapped } });
        if (self.cursor.row == self.bottom - 1) {
            self.scrollRows(self.top, self.bottom, 1);
            self.pending_wrap = false;
        } else self.moveTo(self.cursor.row + 1, self.cursor.col);
    }

    fn reverseLineFeed(self: *State) void {
        if (self.cursor.row == self.top) {
            self.scrollRows(self.top, self.bottom, -1);
            self.pending_wrap = false;
        } else self.moveTo(self.cursor.row -| 1, self.cursor.col);
    }

    fn tabForward(self: *State, n: u16) void {
        var col = self.cursor.col;
        var left = n;
        while (left > 0 and col < self.size.cols - 1) {
            col += 1;
            if (self.tabs.isSet(col)) left -= 1;
        }
        // 行末で折り返しを待っているときは、そのまま待つ
        if (col != self.cursor.col) self.moveTo(self.cursor.row, col);
    }

    fn tabBackward(self: *State, n: u16) void {
        var col = self.cursor.col;
        var left = n;
        while (left > 0 and col > 0) {
            col -= 1;
            if (self.tabs.isSet(col)) left -= 1;
        }
        self.moveTo(self.cursor.row, col);
    }

    fn saved(self: *State) *Saved {
        return if (self.modes.alt_screen) &self.saved_alternate else &self.saved_primary;
    }

    fn saveCursor(self: *State) void {
        self.saved().* = .{
            .cursor = self.cursor,
            .pending_wrap = self.pending_wrap,
            .pen = self.pen,
            .charsets = self.charsets,
            .origin = self.modes.origin,
        };
    }

    fn restoreCursor(self: *State) void {
        const s = self.saved().*;
        // 保存した後に画面が縮んでいることがある
        self.moveTo(s.cursor.row, s.cursor.col);
        self.pending_wrap = s.pending_wrap and self.modes.autowrap and self.cursor.col == self.size.cols - 1;
        self.charsets = s.charsets;
        self.modes.origin = s.origin;
        // 保存した後に、リンクの番号は別のものになっているかもしれない
        var pen = s.pen;
        pen.link = self.pen.link;
        self.setPen(pen);
    }

    // ---- 範囲 ----

    /// bottom は1から数えた最後の行。0 は画面の最後
    fn setMargins(self: *State, top: u16, last: u16) void {
        const bottom = if (last == 0) self.size.rows else @min(last, self.size.rows);
        const whole = top == 0 and bottom == self.size.rows;
        if (!whole and top +| 2 > bottom) return; // 2行以上なければ無視する
        self.top = top;
        self.bottom = bottom;
        self.moveAddressed(0, 0);
    }

    fn scrollRows(self: *State, top: u16, bottom: u16, up: i32) void {
        const height: i32 = bottom - top;
        self.emit(.{ .scroll = .{
            .rect = .{ .top = top, .left = 0, .bottom = bottom, .right = self.size.cols },
            .up = std.math.clamp(up, -height, height),
        } });
    }

    /// カーソルから行末までを左へ動かす。負なら右
    fn shiftCells(self: *State, left: i32) void {
        self.pending_wrap = false;
        const width: i32 = self.size.cols - self.cursor.col;
        self.emit(.{ .scroll = .{
            .rect = .{ .top = self.cursor.row, .left = self.cursor.col, .bottom = self.cursor.row + 1, .right = self.size.cols },
            .left = std.math.clamp(left, -width, width),
        } });
    }

    fn erase(self: *State, rect: Rect, selective: bool) void {
        if (rect.top >= rect.bottom or rect.left >= rect.right) return;
        self.emit(.{ .erase = .{ .rect = rect, .selective = selective } });
    }

    fn eraseRows(self: *State, top: u16, bottom: u16, selective: bool) void {
        self.erase(.{ .top = top, .left = 0, .bottom = bottom, .right = self.size.cols }, selective);
    }

    fn eraseLine(self: *State, kind: u16, selective: bool) void {
        const row = self.cursor.row;
        const left: u16, const right: u16 = switch (kind) {
            0 => .{ self.cursor.col, self.size.cols },
            1 => .{ 0, self.cursor.col + 1 },
            2 => .{ 0, self.size.cols },
            else => return,
        };
        self.cluster_len = 0;
        self.pending_wrap = false;
        self.erase(.{ .top = row, .left = left, .bottom = row + 1, .right = right }, selective);
    }

    fn eraseDisplay(self: *State, kind: u16, selective: bool) void {
        self.cluster_len = 0;
        switch (kind) {
            0 => {
                self.eraseLine(0, selective);
                self.eraseRows(self.cursor.row + 1, self.size.rows, selective);
            },
            1 => {
                self.eraseRows(0, self.cursor.row, selective);
                self.eraseLine(1, selective);
            },
            2 => {
                self.pending_wrap = false;
                self.eraseRows(0, self.size.rows, selective);
            },
            3 => self.emit(.clear_scrollback),
            else => {},
        }
    }

    // ---- モード ----

    fn setPrivateMode(self: *State, mode: u16, on: bool) void {
        const m = &self.modes;
        switch (mode) {
            1 => m.app_cursor = on,
            5 => {
                m.reverse = on;
                self.emit(.{ .prop = .{ .reverse = on } });
            },
            6 => {
                m.origin = on;
                self.moveAddressed(0, 0);
            },
            7 => {
                m.autowrap = on;
                if (!on) self.pending_wrap = false;
            },
            12 => {
                m.cursor_blink = on;
                self.emit(.{ .prop = .{ .cursor_blink = on } });
            },
            25 => {
                m.cursor_visible = on;
                self.emit(.{ .prop = .{ .cursor_visible = on } });
            },
            66 => m.app_keypad = on,
            1000 => m.mouse = if (on) .click else .none,
            1002 => m.mouse = if (on) .drag else .none,
            1003 => m.mouse = if (on) .motion else .none,
            1004 => m.focus_report = on,
            1006 => m.mouse_sgr = on,
            1007 => m.alternate_scroll = on,
            47, 1047 => self.setAltScreen(on),
            1048 => if (on) self.saveCursor() else self.restoreCursor(),
            // 対になっていない指定では、カーソルも動かさない
            1049 => if (on != m.alt_screen) {
                if (on) self.saveCursor();
                self.setAltScreen(on);
                if (!on) self.restoreCursor();
            },
            2004 => m.bracketed_paste = on,
            2026 => m.synchronized = on,
            9001 => m.win32_keys = on,
            else => {},
        }
    }

    fn setAltScreen(self: *State, on: bool) void {
        if (on == self.modes.alt_screen) return;
        self.modes.alt_screen = on;
        self.modes.kitty_keys = self.kittyStack().current();
        self.emit(.{ .prop = .{ .alt_screen = on } });
        if (on) self.eraseRows(0, self.size.rows, false);
    }

    // ---- Kitty キーボード ----

    fn kittyStack(self: *State) *KittyStack {
        return if (self.modes.alt_screen) &self.kitty_alternate else &self.kitty_primary;
    }

    fn kittyKeys(self: *State, s: Csi) void {
        const stack = self.kittyStack();
        // 知らないフラグは落とす。アプリは `?` で尋ねて、使えるものを知る
        const on = s.arg(0, 0) & 1 != 0;
        switch (s.marker) {
            '?' => return self.reply("\x1b[?{d}u", .{@intFromBool(stack.current())}),
            '>' => stack.push(on),
            '<' => stack.pop(s.count(0)),
            '=' => switch (s.arg(1, 1)) {
                1 => stack.set(on),
                2 => if (on) stack.set(true),
                3 => if (on) stack.set(false),
                else => return,
            },
            else => return,
        }
        self.modes.kitty_keys = stack.current();
    }

    fn privateMode(self: *const State, mode: u16) ?bool {
        const m = &self.modes;
        return switch (mode) {
            1 => m.app_cursor,
            5 => m.reverse,
            6 => m.origin,
            7 => m.autowrap,
            12 => m.cursor_blink,
            25 => m.cursor_visible,
            66 => m.app_keypad,
            1000 => m.mouse == .click,
            1002 => m.mouse == .drag,
            1003 => m.mouse == .motion,
            1004 => m.focus_report,
            1006 => m.mouse_sgr,
            1007 => m.alternate_scroll,
            47, 1047, 1049 => m.alt_screen,
            2004 => m.bracketed_paste,
            2026 => m.synchronized,
            9001 => m.win32_keys,
            else => null,
        };
    }

    /// 1 は有効、2 は無効、0 は知らないモード
    fn modeReport(on: ?bool) u8 {
        return if (on orelse return 0) 1 else 2;
    }

    fn csiIntermediate(self: *State, s: Csi) void {
        const kind = s.intermediates[0];
        const n = s.arg(0, 0);
        if (kind == '$' and s.final == 'p') {
            if (s.marker == '?') {
                self.reply("\x1b[?{d};{d}$y", .{ n, modeReport(self.privateMode(n)) });
            } else if (s.marker == 0) {
                const on: ?bool = switch (n) {
                    4 => self.modes.insert,
                    20 => self.modes.newline,
                    else => null,
                };
                self.reply("\x1b[{d};{d}$y", .{ n, modeReport(on) });
            }
            return;
        }
        if (s.marker != 0) return;
        if (kind == '!' and s.final == 'p') return self.softReset();
        if (kind == '"' and s.final == 'q') {
            var pen = self.pen;
            pen.protected = n == 1;
            return self.setPen(pen);
        }
        if (kind == ' ' and s.final == 'q') {
            if (n > 6) return;
            self.cursor_shape = switch (n) {
                0 => null,
                1, 2 => .block,
                3, 4 => .underline,
                else => .bar,
            };
            self.modes.cursor_blink = n == 0 or n % 2 == 1;
            self.emit(.{ .prop = .{ .cursor_shape = self.cursor_shape } });
            self.emit(.{ .prop = .{ .cursor_blink = self.modes.cursor_blink } });
        }
    }

    fn cursorStyle(self: *const State) u8 {
        const steady: u8 = switch (self.cursor_shape orelse .block) {
            .block => 2,
            .underline => 4,
            .bar => 6,
        };
        return if (self.modes.cursor_blink) steady - 1 else steady;
    }

    fn reportSize(self: *State, kind: u16) void {
        const cols: u32 = self.size.cols;
        const rows: u32 = self.size.rows;
        if (kind == 18) return self.reply("\x1b[8;{d};{d}t", .{ rows, cols });
        const cell = self.cell_pixels orelse return;
        switch (kind) {
            14 => self.reply("\x1b[4;{d};{d}t", .{ rows * cell[1], cols * cell[0] }),
            16 => self.reply("\x1b[6;{d};{d}t", .{ cell[1], cell[0] }),
            else => {}, // ウィンドウの操作には応じない
        }
    }

    fn softReset(self: *State) void {
        self.cluster_len = 0;
        self.pending_wrap = false;
        self.top = 0;
        self.bottom = self.size.rows;
        self.charsets = .{};
        self.saved().* = .{};
        self.modes.insert = false;
        self.modes.origin = false;
        self.modes.autowrap = true;
        self.modes.app_cursor = false;
        self.modes.app_keypad = false;
        self.modes.cursor_visible = true;
        self.modes.synchronized = false;
        self.kitty_primary = .{};
        self.kitty_alternate = .{};
        self.modes.kitty_keys = false;
        self.emit(.{ .prop = .{ .cursor_visible = true } });
        self.setPen(.{});
    }

    fn hardReset(self: *State) void {
        self.setAltScreen(false);
        self.softReset();
        self.saved_primary = .{};
        self.saved_alternate = .{};
        self.modes = .{};
        self.cursor_shape = null;
        self.tabs = default_tabs;
        self.palette.changed = @splat(null);
        self.emit(.{ .prop = .{ .reverse = false } });
        self.emit(.{ .prop = .{ .cursor_blink = true } });
        self.emit(.{ .prop = .{ .cursor_shape = null } });
        self.moveTo(0, 0);
        self.eraseRows(0, self.size.rows, false);
    }

    // ---- 文字の属性 ----

    fn setPen(self: *State, pen: core.Pen) void {
        if (std.meta.eql(pen, self.pen)) return;
        self.pen = pen;
        self.emit(.{ .pen = pen });
    }

    fn sgr(self: *State, params: []const parser.Param) void {
        var pen = self.pen;
        if (params.len == 0) pen = .{ .protected = pen.protected, .link = pen.link };
        var i: usize = 0;
        while (i < params.len) {
            // `:` でつながった分は、まとめて1つの指定
            var end = i + 1;
            while (end < params.len and params[end].sub) end += 1;
            const code = params[i].value orelse 0;
            switch (code) {
                38, 48, 58 => {
                    const color: ?core.Color = if (end > i + 1)
                        colonColor(params[i + 1 .. end])
                    else blk: {
                        const color, const used = semicolonColor(params[end..]);
                        end += used;
                        break :blk color;
                    };
                    if (color) |c| switch (code) {
                        38 => pen.fg = c,
                        48 => pen.bg = c,
                        else => pen.underline_color = c,
                    };
                },
                4 => pen.underline = if (end == i + 1) .single else switch (params[i + 1].value orelse 1) {
                    0 => .none,
                    2 => .double,
                    3 => .curly,
                    4 => .dotted,
                    5 => .dashed,
                    else => .single,
                },
                else => if (end == i + 1) applySgr(&pen, code),
            }
            i = end;
        }
        self.setPen(pen);
    }

    fn applySgr(pen: *core.Pen, code: u16) void {
        switch (code) {
            0 => pen.* = .{ .protected = pen.protected, .link = pen.link },
            1 => pen.bold = true,
            2 => pen.faint = true,
            3 => pen.italic = true,
            5, 6 => pen.blink = true,
            7 => pen.reverse = true,
            8 => pen.conceal = true,
            9 => pen.strike = true,
            21 => pen.underline = .double,
            22 => {
                pen.bold = false;
                pen.faint = false;
            },
            23 => pen.italic = false,
            24 => pen.underline = .none,
            25 => pen.blink = false,
            27 => pen.reverse = false,
            28 => pen.conceal = false,
            29 => pen.strike = false,
            30...37 => pen.fg = .{ .indexed = @intCast(code - 30) },
            39 => pen.fg = .default,
            40...47 => pen.bg = .{ .indexed = @intCast(code - 40) },
            49 => pen.bg = .default,
            53 => pen.overline = true,
            55 => pen.overline = false,
            59 => pen.underline_color = .default,
            90...97 => pen.fg = .{ .indexed = @intCast(code - 90 + 8) },
            100...107 => pen.bg = .{ .indexed = @intCast(code - 100 + 8) },
            else => {},
        }
    }

    /// `38:5:n`、`38:2:r:g:b`、`38:2:色空間:r:g:b`
    fn colonColor(params: []const parser.Param) ?core.Color {
        switch (params[0].value orelse return null) {
            5 => return if (params.len >= 2) indexedColor(params[1]) else null,
            2 => return if (params.len >= 5) rgbColor(params[2..5]) else if (params.len == 4) rgbColor(params[1..4]) else null,
            else => return null,
        }
    }

    /// `38;5;n`、`38;2;r;g;b`。使った引数の数も返す
    fn semicolonColor(params: []const parser.Param) struct { ?core.Color, usize } {
        if (params.len == 0) return .{ null, 0 };
        switch (params[0].value orelse 0) {
            5 => return if (params.len >= 2) .{ indexedColor(params[1]), 2 } else .{ null, params.len },
            2 => return if (params.len >= 4) .{ rgbColor(params[1..4]), 4 } else .{ null, params.len },
            else => return .{ null, 1 },
        }
    }

    fn indexedColor(p: parser.Param) ?core.Color {
        return .{ .indexed = std.math.cast(u8, p.value orelse 0) orelse return null };
    }

    fn rgbColor(params: *const [3]parser.Param) ?core.Color {
        var rgb: [3]u8 = undefined;
        for (&rgb, params) |*out, p| out.* = std.math.cast(u8, p.value orelse 0) orelse return null;
        return .{ .rgb = rgb };
    }
};

/// 0x60 から 0x7E までの罫線文字
const dec_graphics = [_]u21{
    '◆',
    '▒',
    '␉',
    '␌',
    '␍',
    '␊',
    '°',
    '±',
    '␤',
    '␋',
    '┘',
    '┐',
    '┌',
    '└',
    '┼',
    '⎺',
    '⎻',
    '─',
    '⎼',
    '⎽',
    '├',
    '┤',
    '┴',
    '┬',
    '│',
    '≤',
    '≥',
    'π',
    '≠',
    '£',
    '·',
};
comptime {
    std.debug.assert(dec_graphics.len == 0x7E - 0x60 + 1);
}
