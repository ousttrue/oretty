//! SKK をアプリにつなぐ。キーの受け渡しと、全ペインで共有する辞書の読み込みと保存。

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("../skk/engine.zig");
const Dictionaries = @import("../skk/dictionaries.zig").Dictionaries;
const config_mod = @import("config.zig");
const keymap_mod = @import("keymap.zig");
const Keymap = keymap_mod.Keymap;
const Chord = keymap_mod.Chord;

pub const Step = struct {
    /// 先にシェルへ送る UTF-8。次に `press` を呼ぶまで有効
    commit: []const u8 = "",
    next: Next = .done,
    request: engine.Result.Request = .none,

    pub const Next = union(enum) {
        done,
        /// このキーを次の文脈へ回す
        pass,
        /// 以降の文脈を飛ばしてシェルへ送る
        shell,
        /// 決まった文字列をシェルへ送る
        text: []const u8,
    };
};

/// 文字を打つキーなら、その文字。空白も含む
pub fn charOf(chord: Chord) ?u21 {
    if (!std.meta.eql(chord.mods, .{})) return null;
    return switch (chord.key) {
        .char => |c| c,
        .named => |named| if (named == .space) ' ' else null,
    };
}

/// キーを1つ SKK に渡す。
pub fn press(e: *engine.Engine, keymap: *const Keymap, chord: Chord) Allocator.Error!Step {
    var input: engine.Input = .{ .char = charOf(chord) };
    if (e.context()) |context| if (keymap.get(context, chord)) |binding| switch (binding) {
        .action => |action| input.action = action,
        .none => return .{},
        // SKK の知らないキーとして渡し、打ちかけのローマ字を片付けさせる
        .pass => return .{ .commit = (try e.feed(.{})).commit, .next = .shell },
        .send_text => |text| return .{ .commit = (try e.feed(.{})).commit, .next = .{ .text = text } },
    };
    const result = try e.feed(input);
    return .{
        .commit = result.commit,
        .next = if (result.consumed) .done else .pass,
        .request = result.request,
    };
}

/// 全ペインで共有するもの。`env` を Engine が指すので、動かさないこと。
pub const Skk = struct {
    dictionaries: Dictionaries,
    env: engine.Env,
    /// 個人辞書の場所が分からなければ、覚えたことは終了までしか残らない
    can_save: bool,
    /// 次に保存を試みる時刻（秒）。覚えたことがなければ null
    save_at: ?f64 = null,
    /// 保存の失敗を知らせたか。続けて何度も出さない
    failed: bool = false,

    /// 確定から保存までの間（秒）。続けて打っていても、これより長くは溜めない
    const save_delay = 5;
    const retry_delay = 30;

    pub fn init(self: *Skk, gpa: Allocator, config: *const config_mod.Skk, user_path: ?[]const u8) Allocator.Error!void {
        self.* = .{
            .dictionaries = .init(gpa, try .init(gpa, user_path orelse "")),
            .env = undefined,
            .can_save = user_path != null,
        };
        errdefer self.dictionaries.deinit();
        self.env = .{
            .table = try .init(gpa, config.kutouten, config.romaji),
            .options = optionsOf(config),
            .dictionary = self.dictionaries.interface(),
            .today = @import("clock.zig").today,
        };
    }

    /// 辞書のほかの設定を替える。`config` は、次に替えるまで残しておくこと。
    /// 失敗したら、前のまま。未確定の文字がある間は呼ばない
    pub fn reconfigure(self: *Skk, gpa: Allocator, config: *const config_mod.Skk) Allocator.Error!void {
        const table: @TypeOf(self.env.table) = try .init(gpa, config.kutouten, config.romaji);
        self.env.table.deinit();
        self.env.table = table;
        self.env.options = optionsOf(config);
    }

    fn optionsOf(config: *const config_mod.Skk) engine.Options {
        return .{
            .egg_like_newline = config.egg_like_newline,
            .delete_implies_kakutei = config.delete_implies_kakutei,
            .auto_start_henkan = config.auto_start_henkan,
            .show_candidates_nth = config.show_candidates_nth,
            .candidate_keys = config.candidate_keys,
            .henkan_point_keys = config.henkan_point_keys,
            .jisx0201 = config.jisx0201,
        };
    }

    pub fn deinit(self: *Skk) void {
        self.env.table.deinit();
        self.dictionaries.deinit();
    }

    pub fn loadUser(self: *Skk, io: std.Io) !void {
        if (self.can_save) try self.dictionaries.user.refresh(io);
    }

    /// キーを渡した後に呼ぶ。覚えたことがあれば、保存の時刻を決める
    pub fn schedule(self: *Skk, now: f64) void {
        if (self.can_save and self.save_at == null and self.dictionaries.user.hasUnsaved()) {
            self.save_at = now + save_delay;
        }
    }

    /// 時刻が来ていれば保存する。失敗しても覚えたことは残り、後でもう一度試す。
    /// 続けて失敗しているときは、最初の1回だけ失敗を返す
    pub fn saveIfDue(self: *Skk, io: std.Io, now: f64) !void {
        if (now < self.save_at orelse return) return;
        self.dictionaries.user.save(io) catch |err| {
            // ほかの oretty が保存しているだけなら、すぐ終わる
            self.save_at = now + @as(f64, if (err == error.WouldBlock) 1 else retry_delay);
            if (err == error.WouldBlock or self.failed) return;
            self.failed = true;
            return err;
        };
        self.save_at = null;
        self.failed = false;
    }

    /// 終了の前に呼ぶ。ほかの oretty が保存していれば、少しだけ待つ
    pub fn saveNow(self: *Skk, io: std.Io) void {
        if (!self.can_save) return;
        for (0..50) |_| {
            self.dictionaries.user.save(io) catch |err| {
                if (err != error.WouldBlock) return;
                io.sleep(.fromMilliseconds(20), .awake) catch return;
                continue;
            };
            return;
        }
    }
};

const testing = std.testing;

test "確定した語を、少し後でファイルに保存する" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/user.dict", .{&tmp.sub_path});
    try tmp.dir.writeFile(io, .{ .sub_path = "user.dict", .data = ";; okuri-nasi entries.\nかんじ /漢字/感じ/\n" });

    var problems: @import("problems.zig").Problems = .init(testing.allocator);
    defer problems.deinit();
    var keymap: Keymap = try .load(testing.allocator, null, &problems);
    defer keymap.deinit();
    var skk: Skk = undefined;
    try skk.init(testing.allocator, &.{}, path);
    defer skk.deinit();
    try skk.loadUser(io);
    var e: engine.Engine = .init(testing.allocator, &skk.env);
    defer e.deinit();

    const S = struct {
        fn type_(en: *engine.Engine, map: *const Keymap, names: []const []const u8) !Step {
            var last: Step = .{};
            for (names) |name| last = try press(en, map, try Chord.parse(name));
            return last;
        }
    };
    // ascii では何も奪わない
    try testing.expect((try S.type_(&e, &keymap, &.{"a"})).next == .pass);
    const step = try S.type_(&e, &keymap, &.{ "ctrl+j", "K", "a", "n", "j", "i", "space", "space", "ctrl+j" });
    try testing.expectEqualStrings("感じ", step.commit);
    try testing.expect(step.next == .done);

    skk.schedule(10);
    skk.schedule(14); // 打ち続けても、先に延ばさない
    try skk.saveIfDue(io, 14.9);
    try testing.expect(skk.dictionaries.user.hasUnsaved());
    try skk.saveIfDue(io, 15);
    try testing.expectEqual(null, skk.save_at);
    const saved = try tmp.dir.readFileAlloc(io, "user.dict", testing.allocator, .limited(4096));
    defer testing.allocator.free(saved);
    try testing.expect(std.mem.indexOf(u8, saved, "かんじ /感じ/漢字/") != null);
}

test "保存できなくても、知らせるのは1回だけで、覚えたことは残る" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/file/user.dict", .{&tmp.sub_path});
    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "" }); // フォルダを作れない

    var skk: Skk = undefined;
    try skk.init(testing.allocator, &.{}, path);
    defer skk.deinit();
    const query: @import("../skk/dict.zig").Query = .{ .section = .okuri_nasi, .midashi = "あ" };
    try skk.dictionaries.user.learn(query, .{ .word = "亜", .annotation = "" });
    skk.schedule(0);
    if (skk.saveIfDue(io, 5)) |_| return error.TestUnexpectedResult else |_| {}
    try skk.saveIfDue(io, 100);
    try testing.expect(skk.dictionaries.user.hasUnsaved());
    try testing.expectEqual(130, skk.save_at.?);
}

test "設定を替えると、次の入力から効く" {
    var problems: @import("problems.zig").Problems = .init(testing.allocator);
    defer problems.deinit();
    var keymap: Keymap = try .load(testing.allocator, null, &problems);
    defer keymap.deinit();
    var skk: Skk = undefined;
    try skk.init(testing.allocator, &.{}, null);
    defer skk.deinit();
    var e: engine.Engine = .init(testing.allocator, &skk.env);
    defer e.deinit();
    _ = try press(&e, &keymap, try .parse("ctrl+j"));
    try testing.expectEqualStrings("。", (try press(&e, &keymap, .fromChar('.'))).commit);

    try skk.reconfigure(testing.allocator, &.{
        .kutouten = .en,
        .romaji = &.{.{ .input = "ka", .output = "蚊" }},
        .henkan_point_keys = "S",
    });
    try testing.expectEqualStrings("．", (try press(&e, &keymap, .fromChar('.'))).commit);
    _ = try press(&e, &keymap, .fromChar('k'));
    try testing.expectEqualStrings("蚊", (try press(&e, &keymap, .fromChar('a'))).commit);
    _ = try press(&e, &keymap, .fromChar('K'));
    try testing.expect(e.state == .direct);
    _ = try press(&e, &keymap, .fromChar('S'));
    try testing.expect(e.state == .preedit);
}
