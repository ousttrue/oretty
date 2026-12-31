//! 開いているタブの一覧。1つのタブに1つのシェルが入る。
//!
//! 画面は「枠」に分かれ、1つの枠に1つ以上のタブが重なる。枠の大きさとタブの並びは
//! ImGui の DockSpace が決める。ここは、その結果を受けて移動先を選び、次回のために配置を保存する。

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Pane = @import("pane.zig").Pane;
const Composer = @import("composer.zig").Composer;
const CopyMode = @import("copy_mode.zig").CopyMode;
const schemes = @import("schemes.zig");
const rules = @import("rules.zig");

pub const Direction = enum(c_int) { left, right, up, down };

pub const Area = struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 0,
    height: f32 = 0,

    pub fn contains(self: Area, x: f64, y: f64) bool {
        return x >= self.x and y >= self.y and x < self.x + self.width and y < self.y + self.height;
    }
};

pub const CopyButtons = struct {
    kind: Area = .{},
    hints: Area = .{},
    copy: Area = .{},
    cancel: Area = .{},
};

pub const Tab = struct {
    /// 配置の保存に使うので、次に起動しても同じ番号になる
    id: c_int,
    pane: *Pane,
    /// 利用者が付けた名前。空なら、シェルから届いたタイトルを使う
    name: std.ArrayList(u8) = .empty,
    /// 名前を打っている間の入力欄
    rename: ?Composer = null,
    copy: ?CopyMode = null,
    /// 最後に描いた、コピーモードの札とボタンの範囲
    copy_buttons: CopyButtons = .{},
    /// 開く場所。画面に出したら null に戻す
    place: ?Place = null,
    /// このタブだけに選んだ配色。保存しない
    scheme: ?schemes.Name = null,
    // ---- 今の見た目。App.updateColors が決める ----
    colors: ?schemes.Scheme = null,
    /// 全体の設定とは別の配色を使っている
    own_colors: bool = false,
    /// タブ名の前に出す印
    mark_buf: [rules.max_mark_bytes]u8 = undefined,
    mark_len: usize = 0,
    // ---- 最後に描いたときの様子 ----
    area: Area = .{},
    /// 枠の中で一番手前にあるか
    visible: bool = false,
    /// 枠の番号
    dock: u32 = 0,
    /// 枠の中での並び順
    order: c_int = 0,
    /// 選ばれた順。大きいほど新しい
    used: u64 = 0,

    /// キーを受ける入力
    pub fn input(self: *Tab) *Composer {
        if (self.rename) |*r| return r;
        if (self.copy) |*c| if (c.field) |*f| return &f.composer;
        return &self.pane.skk;
    }

    /// 今の名前を直すところから始める
    pub fn beginRename(self: *Tab, gpa: Allocator) void {
        if (self.rename != null) return;
        self.endCopy();
        var composer: Composer = .init(gpa, self.pane.skk.env);
        composer.line = .{};
        _ = composer.insert(self.name.items);
        self.rename = composer;
    }

    pub fn endRename(self: *Tab, gpa: Allocator, accept: bool) void {
        if (self.rename) |*r| {
            if (accept) Pane.cleanTitle(gpa, &self.name, r.line.?.text.items);
            r.deinit();
        }
        self.rename = null;
    }

    /// 入れなければ null
    pub fn beginCopy(self: *Tab, gpa: Allocator) ?*CopyMode {
        self.endRename(gpa, false);
        if (self.copy == null) self.copy = .init(self.pane);
        return if (self.copy) |*c| c else null;
    }

    pub fn endCopy(self: *Tab) void {
        if (self.copy) |*c| c.deinit(self.pane);
        self.copy = null;
    }

    pub fn mark(self: *const Tab) []const u8 {
        return self.mark_buf[0..self.mark_len];
    }

    /// 変わったら true
    pub fn setLook(self: *Tab, colors: schemes.Scheme, own: bool, text: []const u8) bool {
        const same_colors = if (self.colors) |old| std.meta.eql(old, colors) else false;
        if (same_colors and self.own_colors == own and std.mem.eql(u8, self.mark(), text)) return false;
        if (!same_colors) self.pane.vt.setDefaultColors(colors.foreground, colors.background, colors.ansi);
        self.colors = colors;
        self.own_colors = own;
        @memcpy(self.mark_buf[0..text.len], text);
        self.mark_len = text.len;
        return true;
    }

    pub fn title(self: *const Tab) []const u8 {
        return if (self.name.items.len > 0) self.name.items else self.pane.title.items;
    }

    /// pane も片付ける
    pub fn destroy(self: *Tab, gpa: Allocator) void {
        self.endRename(gpa, false);
        self.endCopy();
        self.name.deinit(gpa);
        self.pane.destroy();
        gpa.destroy(self);
    }

    pub const Place = struct {
        /// このタブと同じ枠か、その隣
        target: c_int,
        /// null なら同じ枠
        split: ?Direction = null,
    };
};

pub const Tabs = struct {
    gpa: Allocator,
    list: std.ArrayList(*Tab) = .empty,
    /// キーを受けるタブ
    focused: ?*Tab = null,
    next_id: c_int = 1,
    clock: u64 = 0,

    /// 残りのシェルも終わらせる
    pub fn deinit(self: *Tabs) void {
        // 先に全部へ伝えておくと、待つ時間が重ならない
        for (self.list.items) |tab| tab.pane.shell.beginClose();
        for (self.list.items) |tab| tab.destroy(self.gpa);
        self.list.deinit(self.gpa);
    }

    /// pane を引き取る
    pub fn add(self: *Tabs, pane: *Pane, id: ?c_int, place: ?Tab.Place) Allocator.Error!*Tab {
        try self.list.ensureUnusedCapacity(self.gpa, 1);
        const tab = try self.gpa.create(Tab);
        tab.* = .{ .id = id orelse self.next_id, .pane = pane, .place = place };
        self.next_id = @max(self.next_id, tab.id + 1);
        self.list.appendAssumeCapacity(tab);
        return tab;
    }

    /// 一覧から外す。pane と tab は、呼び出し側が片付ける。選ばれていたら、次に選ぶものへ移す
    pub fn detach(self: *Tabs, tab: *Tab) void {
        const i = std.mem.indexOfScalar(*Tab, self.list.items, tab) orelse return;
        _ = self.list.orderedRemove(i);
        if (self.focused == tab) self.focused = self.successor(tab);
    }

    pub fn touch(self: *Tabs, tab: *Tab) void {
        self.focused = tab;
        self.clock += 1;
        tab.used = self.clock;
    }

    pub fn byId(self: *const Tabs, id: c_int) ?*Tab {
        for (self.list.items) |tab| if (tab.id == id) return tab;
        return null;
    }

    pub fn at(self: *const Tabs, x: f64, y: f64) ?*Tab {
        for (self.list.items) |tab| if (tab.visible and tab.area.contains(x, y)) return tab;
        return null;
    }

    /// 同じ枠で最後に使ったもの。なければ全体で最後に使ったもの
    fn successor(self: *const Tabs, closed: *const Tab) ?*Tab {
        var best: ?*Tab = null;
        for (self.list.items) |tab| {
            const b = best orelse {
                best = tab;
                continue;
            };
            const near = tab.dock == closed.dock;
            const best_near = b.dock == closed.dock;
            if (if (near == best_near) tab.used > b.used else near) best = tab;
        }
        return best;
    }

    /// 同じ枠の次（step = 1）か前（step = -1）。端では反対側へ回る
    pub fn beside(self: *const Tabs, from: *Tab, step: enum(i2) { next = 1, previous = -1 }) *Tab {
        const forward = step == .next;
        var closest: ?*Tab = null;
        var wrapped: ?*Tab = null;
        for (self.list.items) |tab| {
            if (tab.dock != from.dock or tab == from) continue;
            const ahead = if (forward) tab.order > from.order else tab.order < from.order;
            const slot = if (ahead) &closest else &wrapped;
            const best = slot.* orelse {
                slot.* = tab;
                continue;
            };
            if (if (forward) tab.order < best.order else tab.order > best.order) slot.* = tab;
        }
        return closest orelse wrapped orelse from;
    }

    /// その向きにあって、辺が重なる枠のうち一番近いもの。同じ近さなら最後に使ったもの
    pub fn toward(self: *const Tabs, from: *const Tab, direction: Direction) ?*Tab {
        const a = from.area;
        var best: ?*Tab = null;
        var best_distance: f32 = 0;
        for (self.list.items) |tab| {
            if (!tab.visible or tab == from or tab.dock == from.dock) continue;
            const b = tab.area;
            const distance = switch (direction) {
                .left => a.x - (b.x + b.width),
                .right => b.x - (a.x + a.width),
                .up => a.y - (b.y + b.height),
                .down => b.y - (a.y + a.height),
            };
            const overlap = switch (direction) {
                .left, .right => @min(a.y + a.height, b.y + b.height) - @max(a.y, b.y),
                .up, .down => @min(a.x + a.width, b.x + b.width) - @max(a.x, b.x),
            };
            if (distance < -1 or overlap <= 0) continue;
            if (best) |old| {
                if (distance > best_distance + 1) continue;
                if (distance >= best_distance - 1 and tab.used < old.used) continue;
            }
            best = tab;
            best_distance = distance;
        }
        return best;
    }
};

/// 保存した配置。1行に1つずつ「番号 名前<タブ>作業フォルダ」が並び（選ばれていたものが先頭）、空行の後に ImGui の設定が入る
pub const Layout = struct {
    tabs: []const Saved,
    docks: []const u8,

    const magic = "oretty-layout 3 ";
    /// 作業フォルダがない
    const old_magic = "oretty-layout 2 ";
    pub const Saved = struct { id: c_int, name: []const u8, cwd: ?[]const u8 };
    /// 壊れたファイルのために、際限なくシェルを起動しない
    pub const max_tabs = 32;
    const max_id = 1_000_000;

    /// 壊れているか、タブがなければ null。ImGui は誤った配置で止まることがあるので、
    /// 書いたときのままであることを確かめる。結果は text を指す
    pub fn parse(text: []const u8, buf: *[max_tabs]Saved) ?Layout {
        const old = std.mem.startsWith(u8, text, old_magic);
        if (!old and !std.mem.startsWith(u8, text, magic)) return null;
        const rest = text[magic.len..];
        if (rest.len < 9 or rest[8] != ' ') return null;
        const sum = std.fmt.parseInt(u32, rest[0..8], 16) catch return null;
        const body = rest[9..];
        if (std.hash.Crc32.hash(body) != sum) return null;
        var count: usize = 0;
        var at: usize = 0;
        while (true) {
            const end = std.mem.indexOfScalarPos(u8, body, at, '\n') orelse return null;
            const line = body[at..end];
            at = end + 1;
            if (line.len == 0) break;
            const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
            const id = std.fmt.parseInt(c_int, line[0..space], 10) catch return null;
            if (id < 1 or id > max_id or count == max_tabs) return null;
            for (buf[0..count]) |saved| if (saved.id == id) return null;
            // どちらも制御文字を含まない
            const name = line[space + 1 ..];
            const tab = std.mem.indexOfScalar(u8, name, '\t') orelse name.len;
            if ((tab == name.len) != old) return null;
            buf[count] = .{ .id = id, .name = name[0..tab], .cwd = if (tab + 1 < name.len) name[tab + 1 ..] else null };
            count += 1;
        }
        if (count == 0) return null;
        return .{ .tabs = buf[0..count], .docks = body[at..] };
    }

    /// タブが1つもなければ、次は1つだけで始まる
    pub fn format(gpa: Allocator, tabs: *const Tabs, docks: []const u8) error{ OutOfMemory, WriteFailed }![]u8 {
        var body: Io.Writer.Allocating = .init(gpa);
        defer body.deinit();
        if (tabs.focused) |tab| try formatTab(&body.writer, tab);
        for (tabs.list.items) |tab| if (tab != tabs.focused) try formatTab(&body.writer, tab);
        try body.writer.print("\n{s}", .{docks});
        return std.fmt.allocPrint(gpa, magic ++ "{x:0>8} {s}", .{ std.hash.Crc32.hash(body.written()), body.written() });
    }

    fn formatTab(w: *Io.Writer, tab: *const Tab) !void {
        try w.print("{d} {s}\t{s}\n", .{ tab.id, tab.name.items, tab.pane.cwd orelse "" });
    }

    pub fn save(gpa: Allocator, io: Io, path: []const u8, tabs: *const Tabs, docks: []const u8) !void {
        const text = try format(gpa, tabs, docks);
        defer gpa.free(text);
        const cwd = Io.Dir.cwd();
        if (std.fs.path.dirname(path)) |parent| try cwd.createDirPath(io, parent);
        var atomic = try cwd.createFileAtomic(io, path, .{ .replace = true });
        defer atomic.deinit(io);
        try atomic.file.writeStreamingAll(io, text);
        try atomic.replace(io);
    }
};

const testing = std.testing;

const Fixture = struct {
    tabs: Tabs = .{ .gpa = testing.allocator },

    fn add(self: *Fixture, dock: u32, order: c_int, area: Area, visible: bool) !*Tab {
        const tab = try self.tabs.add(undefined, null, null);
        tab.dock = dock;
        tab.order = order;
        tab.area = area;
        tab.visible = visible;
        self.tabs.touch(tab);
        return tab;
    }

    fn deinit(self: *Fixture) void {
        for (self.tabs.list.items) |tab| testing.allocator.destroy(tab);
        self.tabs.list.deinit(testing.allocator);
    }
};

test "隣の枠へ移る" {
    // 左に1つ、右は上下に2つ。右上には隠れたタブが重なる
    var f: Fixture = .{};
    defer f.deinit();
    const left = try f.add(1, 0, .{ .x = 0, .y = 0, .width = 100, .height = 200 }, true);
    const top = try f.add(2, 0, .{ .x = 102, .y = 0, .width = 100, .height = 99 }, true);
    const hidden = try f.add(2, 1, .{ .x = 102, .y = 0, .width = 100, .height = 99 }, false);
    const bottom = try f.add(3, 0, .{ .x = 102, .y = 101, .width = 100, .height = 99 }, true);
    try testing.expectEqual(bottom, f.tabs.toward(left, .right).?);
    f.tabs.touch(top); // 同じ近さなら、最後に使ったほう
    try testing.expectEqual(top, f.tabs.toward(left, .right).?);
    try testing.expectEqual(left, f.tabs.toward(bottom, .left).?);
    try testing.expectEqual(bottom, f.tabs.toward(top, .down).?);
    try testing.expectEqual(top, f.tabs.toward(bottom, .up).?);
    try testing.expectEqual(null, f.tabs.toward(left, .left));
    try testing.expectEqual(null, f.tabs.toward(left, .down));
    try testing.expectEqual(null, f.tabs.toward(top, .right));
    try testing.expectEqual(bottom, f.tabs.at(150, 150).?);
    try testing.expectEqual(top, f.tabs.at(150, 50).?);
    try testing.expectEqual(null, f.tabs.at(101, 50)); // 境目
    _ = hidden;
}

test "同じ枠の中を回る" {
    var f: Fixture = .{};
    defer f.deinit();
    const c = try f.add(1, 2, .{}, true);
    const a = try f.add(1, 0, .{}, false);
    const b = try f.add(1, 1, .{}, false);
    const other = try f.add(2, 1, .{}, true);
    try testing.expectEqual(b, f.tabs.beside(a, .next));
    try testing.expectEqual(c, f.tabs.beside(b, .next));
    try testing.expectEqual(a, f.tabs.beside(c, .next));
    try testing.expectEqual(c, f.tabs.beside(a, .previous));
    try testing.expectEqual(other, f.tabs.beside(other, .next));
}

test "閉じたら、同じ枠で最後に使ったタブへ移る" {
    var f: Fixture = .{};
    defer f.deinit();
    const a = try f.add(1, 0, .{}, false);
    const b = try f.add(1, 1, .{}, true);
    const other = try f.add(2, 0, .{}, true);
    f.tabs.touch(b);
    f.tabs.detach(b);
    defer testing.allocator.destroy(b);
    try testing.expectEqual(a, f.tabs.focused.?);
    f.tabs.detach(a);
    defer testing.allocator.destroy(a);
    try testing.expectEqual(other, f.tabs.focused.?);
    // 選んでいないものを閉じても、移らない
    const extra = try f.add(2, 1, .{}, false);
    f.tabs.touch(other);
    f.tabs.detach(extra);
    defer testing.allocator.destroy(extra);
    try testing.expectEqual(other, f.tabs.focused.?);
}

test Layout {
    const gpa = testing.allocator;
    var f: Fixture = .{};
    defer f.deinit();
    _ = try f.add(1, 0, .{}, true);
    const b = try f.add(1, 1, .{}, false);
    _ = try f.add(2, 0, .{}, true);
    f.tabs.touch(b);
    var panes: [3]Pane = undefined;
    var folder = "C:\\日本 語".*;
    for (&panes, [_]?[]u8{ null, &folder, null }, f.tabs.list.items) |*pane, cwd, tab| {
        pane.cwd = cwd;
        tab.pane = pane;
    }
    Pane.cleanTitle(gpa, &b.name, "名前 1\n## ");
    defer b.name.deinit(gpa);
    const text = try Layout.format(gpa, &f.tabs, "[Docking][Data]\nx\n");
    defer gpa.free(text);
    var ids: [Layout.max_tabs]Layout.Saved = undefined;
    const layout = Layout.parse(text, &ids).?;
    for ([_]c_int{ 2, 1, 3 }, [_][]const u8{ "名前 1## ", "", "" }, layout.tabs) |id, name, saved| {
        try testing.expectEqual(id, saved.id);
        try testing.expectEqualStrings(name, saved.name);
    }
    try testing.expectEqualStrings(&folder, layout.tabs[0].cwd.?);
    try testing.expectEqual(null, layout.tabs[1].cwd);
    try testing.expectEqualStrings("[Docking][Data]\nx\n", layout.docks);

    // 1文字でも違えば使わない
    for (0..text.len) |i| {
        text[i] ^= 1;
        defer text[i] ^= 1;
        try testing.expectEqual(null, Layout.parse(text, &ids));
        try testing.expectEqual(null, Layout.parse(text[0..i], &ids));
    }
    // 作業フォルダのない、前の版のもの
    const old_body = "4 a b\n\nx";
    const old = try std.fmt.allocPrint(gpa, "oretty-layout 2 {x:0>8} {s}", .{ std.hash.Crc32.hash(old_body), old_body });
    defer gpa.free(old);
    const from_old = Layout.parse(old, &ids).?;
    try testing.expectEqualStrings("a b", from_old.tabs[0].name);
    try testing.expectEqual(null, from_old.tabs[0].cwd);
    var empty: Tabs = .{ .gpa = gpa };
    const none = try Layout.format(gpa, &empty, "");
    defer gpa.free(none);
    try testing.expectEqual(null, Layout.parse(none, &ids));
}
