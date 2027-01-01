//! 設定画面の中身。どの項目を選び、何に変えるかを決める。描くことと、ファイルに書くことは知らない。

const std = @import("std");
const Allocator = std.mem.Allocator;
const config_mod = @import("config.zig");
const schemes = @import("schemes.zig");
const installed = @import("../font/installed.zig");
const Config = config_mod.Config;
const Setting = config_mod.Setting;
const Value = config_mod.Value;
const Composer = @import("composer.zig").Composer;
const Env = @import("../skk/engine.zig").Env;

/// 1行に出すもの。並びの項目は、中の1つごとと、足すための行に分かれる
pub const Row = struct {
    setting: Setting,
    /// 並びの中の番号。並びの長さと同じなら、足すための行
    item: ?usize = null,

    fn eql(a: Row, b: Row) bool {
        return std.meta.eql(a, b);
    }
};

pub const Change = struct {
    setting: Setting,
    /// 次に `Settings` の関数を呼ぶまで有効
    value: Value,
};

pub fn label(setting: Setting) []const u8 {
    return switch (setting) {
        .@"font.family" => "フォント",
        .@"font.fallback" => "補うフォント",
        .@"font.size" => "文字の大きさ",
        .@"font.color_emoji" => "絵文字を色付きにする",
        .@"font.line_height" => "行の高さ（倍）",
        .@"font.icon_scale" => "アイコンの大きさ（倍）",
        .@"padding.left" => "左",
        .@"padding.top" => "上",
        .@"padding.right" => "右",
        .@"padding.bottom" => "下",
        .@"colors.scheme" => "配色",
        .@"colors.foreground" => "文字",
        .@"colors.background" => "背景",
        .@"colors.selection" => "今のペインの題名の背景",
        .@"colors.search" => "検索で見つけた所の背景",
        .@"colors.black" => "黒",
        .@"colors.red" => "赤",
        .@"colors.green" => "緑",
        .@"colors.yellow" => "黄",
        .@"colors.blue" => "青",
        .@"colors.magenta" => "紫",
        .@"colors.cyan" => "水色",
        .@"colors.white" => "白",
        .@"colors.bright_black" => "明るい黒",
        .@"colors.bright_red" => "明るい赤",
        .@"colors.bright_green" => "明るい緑",
        .@"colors.bright_yellow" => "明るい黄",
        .@"colors.bright_blue" => "明るい青",
        .@"colors.bright_magenta" => "明るい紫",
        .@"colors.bright_cyan" => "明るい水色",
        .@"colors.bright_white" => "明るい白",
        .@"terminal.shell" => "シェル",
        .@"terminal.scrollback" => "履歴の行数",
        .@"terminal.ambiguous_width" => "曖昧幅の文字の幅",
        .@"terminal.clipboard_write" => "アプリにクリップボードへの書き込みを許す",
        .@"skk.dictionaries" => "辞書",
        .@"skk.egg_like_newline" => "変換中の Enter は確定だけ",
        .@"skk.delete_implies_kakutei" => "▼の Backspace で確定する",
        .@"skk.auto_start_henkan" => "「を」や句読点で変換を始める",
        .@"skk.show_candidates_nth" => "何番目から一覧にするか",
        .@"skk.candidate_keys" => "一覧で候補を選ぶキー",
        .@"skk.henkan_point_keys" => "▽を始める大文字",
        .@"skk.kutouten" => "句読点",
        .@"skk.jisx0201" => "半角カナを使う（Ctrl+Q）",
    };
}

/// 空のときに、代わりに見せる文字
pub fn placeholder(row: Row) []const u8 {
    if (row.item != null) return "+ 足す";
    return switch (row.setting) {
        .@"font.family" => "（環境の既定の等幅フォント）",
        .@"terminal.shell" => "（環境の既定のシェル）",
        else => "",
    };
}

pub fn choiceLabel(choice: []const u8) []const u8 {
    return switch (std.meta.stringToEnum(config_mod.Kutouten, choice) orelse return choice) {
        .jp => "。、",
        .en => "．，",
        .@"jp-en" => "。，",
        .@"en-jp" => "．、",
    };
}

const Range = struct { min: f64, max: f64, step: f64 = 1 };

/// ボタンやキーで増減する幅と限り。ファイルに書ける範囲は Config が調べる
fn range(setting: Setting) Range {
    return switch (setting) {
        .@"font.size" => .{ .min = 4, .max = 96 },
        .@"font.line_height" => .{ .min = 0.5, .max = 3, .step = 0.1 },
        .@"font.icon_scale" => .{ .min = 1, .max = 2, .step = 0.1 },
        .@"padding.left", .@"padding.top", .@"padding.right", .@"padding.bottom" => .{ .min = 0, .max = config_mod.Padding.max },
        .@"terminal.scrollback" => .{ .min = 0, .max = 1_000_000, .step = 1000 },
        .@"terminal.ambiguous_width" => .{ .min = 1, .max = 2 },
        .@"skk.show_candidates_nth" => .{ .min = 1, .max = 100 },
        else => .{ .min = 0, .max = std.math.maxInt(u32) },
    };
}

/// row の行に出す文字。並びと文字列のほかは空
pub fn textOf(config: *const Config, row: Row) []const u8 {
    return switch (config.get(row.setting)) {
        .text, .choice => |text| text,
        .list => |items| if (row.item.? < items.len) items[row.item.?] else "",
        else => "",
    };
}

/// 色の項目で、いま使っている色
pub fn colorOf(config: *const Config, setting: Setting) config_mod.Rgb {
    const scheme = config.colors.resolve();
    return switch (setting) {
        .@"colors.foreground" => scheme.foreground,
        .@"colors.background" => scheme.background,
        .@"colors.selection" => scheme.selection,
        .@"colors.search" => scheme.search,
        // ANSI の16色は、番号の順に並んでいる
        else => scheme.ansi[@backingInt(setting) - @backingInt(Setting.@"colors.black")],
    };
}

/// フォントか配色を一覧から選んでいるときの、1行分
pub const Choice = union(enum) {
    /// 空にして、環境に任せる
    default,
    /// 名前を打つ
    type_name,
    name: []const u8,
};

pub const Settings = struct {
    gpa: Allocator,
    env: *const Env,
    /// キーを受けているか。開いたままタブを使うこともできる
    active: bool = true,
    selected: Row = .{ .setting = @fromBackingInt(@as(u8, 0)) },
    /// 選んだ行が見えるところまで送る
    reveal: bool = true,
    /// 選んだ行の文字を打っている間の入力欄
    editor: ?Composer = null,
    /// 選べるフォントの名前。空なら一覧を出さず、名前を打たせる。中身は Settings より長く残しておくこと
    fonts: installed.Names = .{},
    /// フォントの一覧を出していれば、選んでいる行
    picking: ?usize = null,
    /// 配色を選ぶためだけに開いた。選び終えたら閉じる
    scheme_only: bool = false,
    /// 一覧で選んでいるのが、このタブだけの配色なら、その番号。設定には書かない
    tab: ?c_int = null,
    /// 下に出す知らせ。空なら操作の説明を出す
    message: std.ArrayList(u8) = .empty,
    /// 変えた後の値
    arena: std.heap.ArenaAllocator,

    /// `env` は Settings より長く残しておくこと
    pub fn init(gpa: Allocator, env: *const Env) Settings {
        return .{ .gpa = gpa, .env = env, .arena = .init(gpa) };
    }

    pub fn deinit(self: *Settings) void {
        self.endEdit();
        self.message.deinit(self.gpa);
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn say(self: *Settings, comptime fmt: []const u8, args: anytype) void {
        self.message.clearRetainingCapacity();
        self.message.print(self.gpa, fmt, args) catch {};
    }

    pub fn endEdit(self: *Settings) void {
        if (self.editor) |*editor| editor.deinit();
        self.editor = null;
    }

    /// 設定が変わって並びが短くなっても、ある行を指すようにする
    pub fn fit(self: *Settings, config: *const Config) void {
        switch (config.get(self.selected.setting)) {
            .list => |items| self.selected.item = @min(self.selected.item orelse 0, items.len),
            else => self.selected.item = null,
        }
    }

    pub fn select(self: *Settings, row: Row) void {
        if (!self.selected.eql(row)) self.endEdit();
        self.picking = null;
        self.tab = null;
        self.selected = row;
        self.message.clearRetainingCapacity();
    }

    pub fn move(self: *Settings, config: *const Config, down: bool) void {
        self.fit(config);
        if (self.picking) |*at| {
            at.* = if (down) @min(at.* + 1, self.choiceCount() - 1) else at.* -| 1;
            self.reveal = true;
            return;
        }
        var previous: ?Row = null;
        var rows: Rows = .{ .config = config };
        while (rows.next()) |row| {
            if (!down and row.eql(self.selected)) break;
            if (down and previous != null and previous.?.eql(self.selected)) {
                previous = row;
                break;
            }
            previous = row;
        }
        self.select(previous orelse return);
        self.reveal = true;
    }

    /// 選んだ行の値を1つ進めるか戻す
    pub fn step(self: *Settings, config: *const Config, up: bool) ?Change {
        if (self.picking != null) return null;
        self.fit(config);
        self.message.clearRetainingCapacity();
        const setting = self.selected.setting;
        const old = config.get(setting);
        const r = range(setting);
        const by = if (up) r.step else -r.step;
        const new: Value = switch (old) {
            .boolean => .{ .boolean = up },
            .integer => |n| .{ .integer = @intFromFloat(std.math.clamp(@as(f64, @floatFromInt(n)) + by, r.min, r.max)) },
            .number => |n| .{ // 1.2000000000000002 のような端数を残さない
                .number = std.math.clamp(@round((n + by) * 1000) / 1000, r.min, r.max),
            },
            .choice => |now| choice: {
                const all = config_mod.choicesOf(setting);
                for (all, 0..) |name, i| if (std.mem.eql(u8, name, now)) {
                    break :choice .{ .choice = all[(i + if (up) 1 else all.len - 1) % all.len] };
                };
                unreachable;
            },
            .text, .list, .color => return null,
        };
        return if (new.eql(old)) null else .{ .setting = setting, .value = new };
    }

    /// 一覧の先頭に置く、フォントの名前でない行
    fn extraChoices(self: *const Settings) usize {
        return switch (self.selected.setting) {
            .@"colors.scheme" => if (self.tab == null) 0 else 1,
            .@"font.family" => 2,
            else => 1,
        };
    }

    fn names(self: *const Settings) []const []const u8 {
        return switch (self.selected.setting) {
            .@"colors.scheme" => config_mod.choicesOf(.@"colors.scheme"),
            .@"font.fallback" => self.fonts.fallback,
            else => self.fonts.monospaced,
        };
    }

    pub fn choiceCount(self: *const Settings) usize {
        return self.extraChoices() + self.names().len;
    }

    pub fn choiceAt(self: *const Settings, at: usize) Choice {
        const extra = self.extraChoices();
        if (self.tab != null and at == 0) return .default;
        if (at >= extra) return .{ .name = self.names()[at - extra] };
        return if (at + 1 == extra) .type_name else .default;
    }

    /// 一覧を出し、今のフォントを選んでおく。一覧になければ、名前を打つ行にする
    fn startPick(self: *Settings, config: *const Config) void {
        const now = textOf(config, self.selected);
        self.message.clearRetainingCapacity();
        self.reveal = true;
        self.picking = if (now.len == 0) 0 else self.extraChoices() -| 1;
        for (self.names(), self.extraChoices()..) |name, i| if (std.ascii.eqlIgnoreCase(name, now)) {
            self.picking = i;
        };
    }

    /// 一覧で選んでいて、まだ決めていない配色
    pub fn trying(self: *const Settings) ?schemes.Name {
        if (!self.choosingScheme()) return null;
        return switch (self.choiceAt(self.picking.?)) {
            .name => |name| std.meta.stringToEnum(schemes.Name, name),
            else => null, // タブの配色を、自動に戻す
        };
    }

    /// 配色の一覧を出しているか
    pub fn choosingScheme(self: *const Settings) bool {
        return self.picking != null and self.selected.setting == .@"colors.scheme";
    }

    /// タブだけの配色の一覧を出す。now は、今そのタブに選んであるもの
    pub fn chooseTabScheme(self: *Settings, tab: c_int, now: ?schemes.Name) void {
        self.select(.{ .setting = .@"colors.scheme" });
        self.active = true;
        self.tab = tab;
        self.reveal = true;
        self.picking = if (now) |name| @as(usize, @backingInt(name)) + self.extraChoices() else 0;
    }

    /// 配色の一覧を出す
    pub fn chooseScheme(self: *Settings, config: *const Config) void {
        self.select(.{ .setting = .@"colors.scheme" });
        self.active = true;
        self.startPick(config);
    }

    /// 一覧を閉じて、元の行へ戻る
    pub fn endPick(self: *Settings) void {
        self.picking = null;
        self.tab = null;
        self.reveal = true;
    }

    fn pick(self: *Settings, config: *const Config, at: usize) Allocator.Error!?Change {
        self.endPick();
        const name = switch (self.choiceAt(@min(at, self.choiceCount() - 1))) {
            .default => "",
            .type_name => {
                try self.startEdit(config);
                return null;
            },
            .name => |name| name,
        };
        if (self.selected.setting == .@"colors.scheme") {
            const new: Value = .{ .choice = name };
            return if (new.eql(config.get(.@"colors.scheme"))) null else .{ .setting = .@"colors.scheme", .value = new };
        }
        return self.withText(config, name);
    }

    /// 入と切、選択肢なら変え、ほかは入力を始める。フォントは一覧を出し、出ていれば選ぶ
    pub fn edit(self: *Settings, config: *const Config) Allocator.Error!?Change {
        self.fit(config);
        if (self.picking) |at| return self.pick(config, at);
        switch (config.get(self.selected.setting)) {
            .boolean => |on| return self.step(config, !on),
            .choice => if (self.selected.setting == .@"colors.scheme") {
                self.startPick(config);
                return null;
            } else return self.step(config, true),
            else => {},
        }
        const font = self.selected.setting == .@"font.family" or self.selected.setting == .@"font.fallback";
        if (font and self.names().len > 0 and self.editor == null) self.startPick(config) else try self.startEdit(config);
        return null;
    }

    fn startEdit(self: *Settings, config: *const Config) Allocator.Error!void {
        var buf: [64]u8 = undefined;
        const text = switch (config.get(self.selected.setting)) {
            .boolean, .choice => unreachable, // edit が先に変える
            .integer => |n| std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable,
            // とても大きい数や小さい数は、設定が受け付けない
            .number => |n| std.fmt.bufPrint(&buf, "{d}", .{n}) catch "",
            .color => |c| std.fmt.bufPrint(&buf, "{s}", .{&config_mod.colorText(c orelse colorOf(config, self.selected.setting))}) catch unreachable,
            .text, .list => textOf(config, self.selected),
        };
        if (self.editor != null) return;
        self.message.clearRetainingCapacity();
        var composer: Composer = .init(self.gpa, self.env);
        errdefer composer.deinit();
        composer.line = .{};
        try composer.line.?.insert(self.gpa, text);
        // 欄に入らない分や制御文字が、直したときに黙って消えないようにする
        if (!std.mem.eql(u8, composer.line.?.text.items, text)) {
            composer.deinit();
            self.say("長すぎるか、制御文字があるので、ここでは直せません", .{});
            return;
        }
        self.editor = composer;
        self.reveal = true;
    }

    /// 入力を終える。値として読めなければ、欄を開いたままにする
    pub fn accept(self: *Settings, config: *const Config) Allocator.Error!?Change {
        self.fit(config);
        self.message.clearRetainingCapacity();
        const editor = if (self.editor) |*e| e else return null;
        return self.withText(config, editor.line.?.text.items);
    }

    /// 選んだ行を、given を打ったときの値に変える
    fn withText(self: *Settings, config: *const Config, given: []const u8) Allocator.Error!?Change {
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        const text = try a.dupe(u8, given);
        const setting = self.selected.setting;
        const old = config.get(setting);
        const new: Value = switch (old) {
            .integer => .{ .integer = std.fmt.parseInt(u32, text, 10) catch {
                self.say("0 以上の整数で書きます", .{});
                return null;
            } },
            .number => .{ .number = std.fmt.parseFloat(f64, text) catch {
                self.say("数で書きます", .{});
                return null;
            } },
            .text => .{ .text = text },
            .color => .{ .color = if (text.len == 0) null else config_mod.parseColor(text) orelse {
                self.say("#rrggbb の形で書きます（例: #ff8800）", .{});
                return null;
            } },
            .list => |items| .{ .list = try replaced(a, items, self.selected.item.?, text) },
            .boolean, .choice => unreachable, // 欄を開かない
        };
        self.endEdit();
        return if (new.eql(old)) null else .{ .setting = setting, .value = new };
    }

    /// 並びの中の1つなら消す。足すための行なら、並び全体を既定に戻す
    pub fn reset(self: *Settings, config: *const Config) Allocator.Error!?Change {
        if (self.picking != null) return null;
        self.fit(config);
        self.endEdit();
        self.message.clearRetainingCapacity();
        const setting = self.selected.setting;
        const old = config.get(setting);
        var new = config_mod.defaultOf(setting);
        if (old == .list) if (self.selected.item.? < old.list.len) {
            _ = self.arena.reset(.retain_capacity);
            new = .{ .list = try replaced(self.arena.allocator(), old.list, self.selected.item.?, "") };
        };
        return if (new.eql(old)) null else .{ .setting = setting, .value = new };
    }

    /// at の1つを text に替える。空なら消し、並びの終わりなら足す
    fn replaced(a: Allocator, items: []const []const u8, at: usize, text: []const u8) Allocator.Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        // 変える間に設定が読み直されても困らないように写す
        for (items, 0..) |item, i| if (i != at) try out.append(a, try a.dupe(u8, item));
        if (text.len > 0) try out.insert(a, at, text);
        return out.items;
    }
};

/// 画面に出す順に、すべての行をたどる
pub const Rows = struct {
    config: *const Config,
    index: usize = 0,
    item: usize = 0,

    pub fn next(self: *Rows) ?Row {
        const all = comptime std.enums.values(Setting);
        if (self.index == all.len) return null;
        const setting = all[self.index];
        switch (self.config.get(setting)) {
            .list => |items| {
                const item = self.item;
                if (item < items.len) {
                    self.item += 1;
                } else {
                    self.item = 0;
                    self.index += 1;
                }
                return .{ .setting = setting, .item = item };
            },
            else => {
                self.index += 1;
                return .{ .setting = setting };
            },
        }
    }
};

const testing = std.testing;
const Problems = @import("problems.zig").Problems;
const Skk = @import("skk.zig").Skk;

const Fixture = struct {
    skk: Skk,
    config: Config,
    settings: Settings,

    fn init(self: *Fixture, source: []const u8) !void {
        var problems: Problems = .init(testing.allocator);
        defer problems.deinit();
        try self.skk.init(testing.allocator, &.{}, null);
        self.config = (try Config.load(testing.allocator, source, &problems)).?;
        self.settings = .init(testing.allocator, &self.skk.env);
    }

    fn deinit(self: *Fixture) void {
        self.settings.deinit();
        self.config.deinit();
        self.skk.deinit();
    }

    fn enter(self: *Fixture, row: Row, text: []const u8) !?Change {
        self.settings.select(row);
        try testing.expectEqual(null, try self.settings.edit(&self.config));
        const line = &self.settings.editor.?.line.?;
        _ = line.perform(.@"line_edit.kill_to_start");
        try line.insert(testing.allocator, text);
        return self.settings.accept(&self.config);
    }

    fn expectList(change: ?Change, expected: []const []const u8) !void {
        try testing.expect(change.?.value.eql(.{ .list = expected }));
    }
};

test "行の移動は両端で止まり、並びの中も1つずつ進む" {
    var f: Fixture = undefined;
    try f.init("[font]\nfallback = [\"a\", \"b\"]");
    defer f.deinit();
    const s = &f.settings;
    s.move(&f.config, false);
    try testing.expectEqual(Row{ .setting = .@"font.family" }, s.selected);
    for (0..3) |i| {
        s.move(&f.config, true);
        try testing.expectEqual(Row{ .setting = .@"font.fallback", .item = i }, s.selected);
    }
    s.move(&f.config, true);
    try testing.expectEqual(Row{ .setting = .@"font.size" }, s.selected);
    s.move(&f.config, false);
    try testing.expectEqual(Row{ .setting = .@"font.fallback", .item = 2 }, s.selected);
    for (0..100) |_| s.move(&f.config, true);
    try testing.expectEqual(Row{ .setting = .@"skk.jisx0201" }, s.selected);
}

test "増減、入と切、選択肢" {
    var f: Fixture = undefined;
    try f.init("[font]\nsize = 95.5\n[terminal]\nscrollback = 500");
    defer f.deinit();
    const s = &f.settings;
    s.select(.{ .setting = .@"font.size" });
    try testing.expectEqual(96.0, s.step(&f.config, true).?.value.number);
    try testing.expectEqual(94.5, s.step(&f.config, false).?.value.number);
    s.select(.{ .setting = .@"font.line_height" });
    try testing.expectEqual(1.1, s.step(&f.config, true).?.value.number);
    try testing.expectEqual(0.9, s.step(&f.config, false).?.value.number);
    s.select(.{ .setting = .@"terminal.scrollback" });
    try testing.expectEqual(0, s.step(&f.config, false).?.value.integer);
    s.select(.{ .setting = .@"terminal.ambiguous_width" });
    try testing.expectEqual(null, s.step(&f.config, false));
    s.select(.{ .setting = .@"font.color_emoji" });
    try testing.expectEqual(null, s.step(&f.config, true));
    try testing.expect(!(try s.edit(&f.config)).?.value.boolean);
    s.select(.{ .setting = .@"skk.kutouten" });
    try testing.expectEqualStrings("en", (try s.edit(&f.config)).?.value.choice);
    try testing.expectEqualStrings("en-jp", s.step(&f.config, false).?.value.choice);
    try testing.expectEqual(null, s.editor);
}

test "フォントを一覧から選ぶ" {
    var f: Fixture = undefined;
    try f.init("[font]\nfamily = \"consolas\"\nfallback = [\"a\"]");
    defer f.deinit();
    const s = &f.settings;
    s.fonts = .{ .monospaced = &.{ "B", "Consolas", "Z" }, .fallback = &.{ "B", "Consolas", "Noto Sans JP", "Z" } };
    // 今のものから始まる
    try testing.expectEqual(null, try s.edit(&f.config));
    try testing.expectEqualStrings("Consolas", s.choiceAt(s.picking.?).name);
    for (0..9) |_| s.move(&f.config, true);
    try testing.expectEqual(null, s.step(&f.config, true));
    try testing.expectEqual(null, try s.reset(&f.config));
    try testing.expectEqualStrings("Z", (try s.edit(&f.config)).?.value.text);
    try testing.expectEqual(null, s.picking);
    // 環境に任せる
    _ = try s.edit(&f.config);
    for (0..9) |_| s.move(&f.config, false);
    try testing.expectEqualStrings("", (try s.edit(&f.config)).?.value.text);
    // 名前を打つ
    _ = try s.edit(&f.config);
    s.picking = 1;
    try testing.expectEqual(null, try s.edit(&f.config));
    try testing.expectEqualStrings("consolas", s.editor.?.line.?.text.items);
    // 並びに足す。一覧にないものなら、名前を打つ行から始まる
    s.select(.{ .setting = .@"font.fallback", .item = 0 });
    _ = try s.edit(&f.config);
    try testing.expectEqual(Choice.type_name, s.choiceAt(s.picking.?));
    s.select(.{ .setting = .@"font.fallback", .item = 1 });
    try testing.expectEqual(null, s.picking);
    _ = try s.edit(&f.config);
    s.picking = 3;
    try Fixture.expectList(try s.edit(&f.config), &.{ "a", "Noto Sans JP" });
}

test "配色と色" {
    var f: Fixture = undefined;
    try f.init("[colors]\nscheme = \"nord\"\nred = \"#010203\"");
    defer f.deinit();
    const s = &f.settings;
    s.select(.{ .setting = .@"colors.scheme" });
    try testing.expectEqualStrings("one-half-dark", s.step(&f.config, true).?.value.choice);
    try testing.expectEqual(null, try s.edit(&f.config));
    try testing.expectEqualStrings("nord", s.choiceAt(s.picking.?).name);
    // 動くだけなら試すだけで、やめれば元のまま
    try testing.expectEqual(schemes.Name.nord, s.trying().?);
    s.move(&f.config, true);
    try testing.expectEqual(schemes.Name.@"one-half-dark", s.trying().?);
    s.endPick();
    try testing.expectEqual(null, s.trying());
    s.select(.{ .setting = .@"font.size" });
    s.chooseScheme(&f.config);
    try testing.expectEqual(schemes.Name.nord, s.trying().?);
    s.endPick();
    _ = try s.edit(&f.config);
    s.picking = s.choiceCount() - 1;
    try testing.expectEqualStrings("solarized-light", (try s.edit(&f.config)).?.value.choice);
    try testing.expectEqual(null, s.picking);

    // タブだけの配色。先頭は、自動に戻す行
    s.chooseTabScheme(3, null);
    try testing.expect(s.choosingScheme());
    try testing.expectEqual(null, s.trying());
    s.move(&f.config, true);
    try testing.expectEqual(schemes.Name.oretty, s.trying().?);
    s.chooseTabScheme(3, .nord);
    try testing.expectEqual(3, s.tab.?);
    try testing.expectEqual(schemes.Name.nord, s.trying().?);
    s.endPick();
    try testing.expectEqual(null, s.tab);

    const nord = f.config.colors.resolve();
    try testing.expectEqual(config_mod.Rgb{ 1, 2, 3 }, colorOf(&f.config, .@"colors.red"));
    try testing.expectEqual(nord.ansi[15], colorOf(&f.config, .@"colors.bright_white"));
    // 空にすると、配色のままに戻る
    try testing.expectEqual(null, (try f.enter(.{ .setting = .@"colors.red" }, "")).?.value.color);
    try testing.expectEqual(null, try f.enter(.{ .setting = .@"colors.blue" }, ""));
}

test "文字と数の入力" {
    var f: Fixture = undefined;
    try f.init("[terminal]\nshell = \"a\\nb\"\n[font]\nfallback = [\"a\", \"b\"]");
    defer f.deinit();
    const s = &f.settings;
    try testing.expectEqualStrings("漢字", (try f.enter(.{ .setting = .@"font.family" }, "漢字")).?.value.text);
    try testing.expectEqual(null, try f.enter(.{ .setting = .@"font.family" }, ""));
    try testing.expectEqual(20.5, (try f.enter(.{ .setting = .@"font.size" }, "20.5")).?.value.number);
    try testing.expectEqual(@as(?config_mod.Rgb, .{ 0xFF, 0x88, 0 }), (try f.enter(.{ .setting = .@"colors.red" }, "#ff8800")).?.value.color);
    try testing.expectEqual(null, try f.enter(.{ .setting = .@"colors.red" }, "ff8800"));
    try testing.expect(s.editor != null and s.message.items.len > 0);
    // 読めない数なら、欄を残す
    try testing.expectEqual(null, try f.enter(.{ .setting = .@"terminal.scrollback" }, "-1"));
    try testing.expect(s.editor != null and s.message.items.len > 0);
    // ほかの行を選ぶと、打ちかけは捨てる
    s.select(.{ .setting = .@"font.size" });
    try testing.expect(s.editor == null and s.message.items.len == 0);
    // 改行のある値は、欄に入れると壊れるので開かない
    s.select(.{ .setting = .@"terminal.shell" });
    try testing.expectEqual(null, try s.edit(&f.config));
    try testing.expect(s.editor == null and s.message.items.len > 0);

    try Fixture.expectList(try f.enter(.{ .setting = .@"font.fallback", .item = 0 }, "x"), &.{ "x", "b" });
    try Fixture.expectList(try f.enter(.{ .setting = .@"font.fallback", .item = 1 }, ""), &.{"a"});
    try Fixture.expectList(try f.enter(.{ .setting = .@"font.fallback", .item = 2 }, "c"), &.{ "a", "b", "c" });
    try testing.expectEqual(null, try f.enter(.{ .setting = .@"font.fallback", .item = 2 }, ""));
    s.select(.{ .setting = .@"font.fallback", .item = 0 });
    try Fixture.expectList(try s.reset(&f.config), &.{"b"});
    s.select(.{ .setting = .@"font.fallback", .item = 2 });
    try Fixture.expectList(try s.reset(&f.config), &.{});
    s.select(.{ .setting = .@"font.size" });
    try testing.expectEqual(null, try s.reset(&f.config));
}
