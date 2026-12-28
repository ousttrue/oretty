//! キー入力を文字にするところ。SKK と1行入力を重ねて持つ。
//!
//! 確定した文字の行き先は、シェルか、1行入力の欄になる。SKK が登録する語や文字コードを尋ねると、
//! 新しい SKK と欄を1段重ね、終わると元の SKK に結果を渡す。登録の途中でまた登録に入れる。

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("../skk/engine.zig");
const Engine = engine.Engine;
const Action = @import("action.zig").Action;
const LineEdit = @import("line_edit.zig").LineEdit;
const keymap_mod = @import("keymap.zig");
const Keymap = keymap_mod.Keymap;
const Chord = keymap_mod.Chord;
const skk = @import("skk.zig");

/// `Composer.press` の結果
pub const Step = struct {
    /// 先にシェルへ送る UTF-8。次に `press` を呼ぶまで有効。1行入力の間はいつも空
    commit: []const u8 = "",
    next: Next = .done,

    pub const Next = union(enum) {
        done,
        /// このキーを次の文脈へ回す。1行入力の間は、最後までシェルへ送らないこと
        pass,
        /// 以降の文脈を飛ばしてシェルへ送る
        shell,
        /// 決まった文字列をシェルへ送る
        text: []const u8,
        /// 1行入力の文脈に割り当てられた、編集のほかの操作
        action: Action,
        /// 候補を消してよいか確かめ、よければ `deleteCandidate` を呼ぶ
        confirm_delete,
        /// 一番下の欄の入力が終わった。中身は `line`
        accept,
        cancel,
    };
};

pub const Composer = struct {
    gpa: Allocator,
    env: *const engine.Env,
    root: Engine,
    /// 確定した文字を入れる欄。null ならシェルへ送る
    line: ?LineEdit = null,
    /// 重なっている辞書登録。最後のものがキーを受ける
    levels: std.ArrayList(*Level) = .empty,
    /// 登録を終えて確定した文字
    out: std.ArrayList(u8) = .empty,

    const Level = struct {
        engine: Engine,
        line: LineEdit = .{},
        prompt: []const u8,
    };

    pub const max_levels = 8;

    /// `env` は Composer より長く、同じ場所に置いておくこと。
    pub fn init(gpa: Allocator, env: *const engine.Env) Composer {
        return .{ .gpa = gpa, .env = env, .root = .init(gpa, env) };
    }

    pub fn deinit(self: *Composer) void {
        while (self.levels.pop()) |level| self.destroyLevel(level);
        self.levels.deinit(self.gpa);
        self.out.deinit(self.gpa);
        if (self.line) |*line| line.deinit(self.gpa);
        self.root.deinit();
        self.* = undefined;
    }

    fn destroyLevel(self: *Composer, level: *Level) void {
        level.engine.deinit();
        level.line.deinit(self.gpa);
        self.gpa.free(level.prompt);
        self.gpa.destroy(level);
    }

    /// キーを受ける SKK
    pub fn top(self: *Composer) *Engine {
        return if (self.levels.getLastOrNull()) |level| &level.engine else &self.root;
    }

    /// 文字を受ける欄。null ならシェルへ送っている
    pub fn topLine(self: *Composer) ?*LineEdit {
        if (self.levels.getLastOrNull()) |level| return &level.line;
        return if (self.line) |*line| line else null;
    }

    /// 重なっている登録の見出し。なければ空
    pub fn prompt(self: *const Composer) []const u8 {
        return if (self.levels.getLastOrNull()) |level| level.prompt else "";
    }

    /// 未確定のものや、途中の登録があるか
    pub fn busy(self: *const Composer) bool {
        return self.levels.items.len > 0 or self.root.composing();
    }

    pub fn press(self: *Composer, keymap: *const Keymap, chord: Chord) Allocator.Error!Step {
        self.out.clearRetainingCapacity();
        const e = self.top();
        const step = try skk.press(e, keymap, chord);
        switch (step.request) {
            .none => {},
            .confirm_delete => return .{ .next = .confirm_delete },
            .ask => {
                errdefer e.cancelQuestion();
                // 確定した文字は、今の欄に入れてから重ねる
                try self.deliver(step.commit);
                try self.ask(e);
                return .{ .commit = self.out.items };
            },
        }
        const line = self.topLine() orelse return .{ .commit = step.commit, .next = switch (step.next) {
            .done => .done,
            .pass => .pass,
            .shell => .shell,
            .text => |text| .{ .text = text },
        } };
        try line.insert(self.gpa, step.commit);
        switch (step.next) {
            // 行き先はシェルではないので、シェルへ送るキーは捨てる
            .done, .shell => return .{},
            .text => |text| {
                try line.insert(self.gpa, text);
                return .{};
            },
            .pass => {},
        }
        if (keymap.get(.line_edit, chord)) |binding| switch (binding) {
            .action => |action| switch (action) {
                .@"line_edit.accept" => return self.finish(true),
                .@"line_edit.cancel" => return self.finish(false),
                else => return if (line.perform(action)) .{} else .{ .next = .{ .action = action } },
            },
            .send_text => |text| {
                try line.insert(self.gpa, text);
                return .{};
            },
            .none, .pass => return .{},
        };
        const char = skk.charOf(chord) orelse return .{ .next = .pass };
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(char, &buf) catch return .{};
        try line.insert(self.gpa, buf[0..len]);
        return .{};
    }

    /// 貼り付けなど、SKK を通さない文字。欄がなければ false
    pub fn insert(self: *Composer, text: []const u8) bool {
        const line = self.topLine() orelse return false;
        line.insert(self.gpa, text) catch {};
        return true;
    }

    pub fn deleteCandidate(self: *Composer) Allocator.Error!void {
        try self.top().deleteCandidate();
    }

    fn deliver(self: *Composer, text: []const u8) Allocator.Error!void {
        if (self.topLine()) |line| try line.insert(self.gpa, text) else try self.out.appendSlice(self.gpa, text);
    }

    fn ask(self: *Composer, e: *Engine) Allocator.Error!void {
        const depth = self.levels.items.len + 1;
        if (depth > max_levels) {
            e.cancelQuestion();
            e.notice = .too_deep;
            return;
        }
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(self.gpa);
        const question = e.question();
        switch (question) {
            .char_code => try text.appendSlice(self.gpa, "文字コード (16-1 / 3021 / U+4E9C): "),
            .word => |word| {
                try text.appendNTimes(self.gpa, '[', depth);
                try text.appendSlice(self.gpa, "辞書登録");
                try text.appendNTimes(self.gpa, ']', depth);
                // 送りありは「か*く」と見せる。見出しの最後は子音
                const midashi = word.query.midashi;
                try text.print(self.gpa, " {s}{s}{s}: ", if (word.query.okuri) |okuri|
                    .{ midashi[0 .. midashi.len - 1], "*", okuri }
                else
                    .{ midashi, "", "" });
            },
        }

        try self.levels.ensureUnusedCapacity(self.gpa, 1);
        const level = try self.gpa.create(Level);
        errdefer self.gpa.destroy(level);
        level.* = .{ .engine = .init(self.gpa, self.env), .prompt = try text.toOwnedSlice(self.gpa) };
        if (question == .word) {
            level.engine.mode = .hiragana;
            if (question.word.numeric) level.engine.notice = .number_kinds;
        }
        self.levels.appendAssumeCapacity(level);
    }

    fn finish(self: *Composer, accepted: bool) Allocator.Error!Step {
        const level = self.levels.pop() orelse return .{ .next = if (accepted) .accept else .cancel };
        defer self.destroyLevel(level);
        const parent = self.top();
        if (accepted) {
            try self.deliver(try parent.answer(level.line.text.items));
        } else parent.cancelQuestion();
        return .{ .commit = self.out.items };
    }
};

const testing = std.testing;
const Problems = @import("problems.zig").Problems;

test "欄に打つと、シェルには何も届かず、SKK も編集も使える" {
    const gpa = testing.allocator;
    var problems: Problems = .init(gpa);
    defer problems.deinit();
    var keymap: Keymap = try .load(gpa, null, &problems);
    defer keymap.deinit();
    var s: skk.Skk = undefined;
    try s.init(gpa, &.{}, null);
    defer s.deinit();
    try s.dictionaries.user.learn(.{ .section = .okuri_nasi, .midashi = "かんじ" }, .{ .word = "漢字", .annotation = "" });
    var c: Composer = .init(gpa, &s.env);
    defer c.deinit();
    c.line = .{};

    const type_ = struct {
        fn f(composer: *Composer, map: *const Keymap, keys: []const u8) !Step.Next {
            var last: Step = .{};
            var it = std.mem.tokenizeScalar(u8, keys, ' ');
            while (it.next()) |token| {
                if (Chord.parse(token)) |chord| {
                    last = try composer.press(map, chord);
                    try testing.expectEqualStrings("", last.commit);
                } else |_| for (token) |b| {
                    last = try composer.press(map, .fromChar(b));
                    try testing.expectEqualStrings("", last.commit);
                }
            }
            return last.next;
        }
    }.f;
    try testing.expect(try type_(&c, &keymap, "ab space c left left") == .done);
    try testing.expectEqualStrings("ab", c.line.?.before());
    // 変換中の Enter は、確定してそのまま決定になる
    try testing.expect(try type_(&c, &keymap, "end ctrl+j Kanji space enter") == .accept);
    try testing.expectEqualStrings("ab c漢字", c.line.?.text.items);
    // 変換中の Ctrl+G と Backspace は SKK が受ける
    try testing.expect(try type_(&c, &keymap, "Kana ctrl+g") == .done);
    try testing.expect(try type_(&c, &keymap, "Ka backspace backspace backspace") == .done);
    try testing.expectEqualStrings("ab c漢", c.line.?.text.items);
    try testing.expect(try type_(&c, &keymap, "ctrl+g") == .cancel);
    // 欄が使わないキーは、次の文脈へ
    try testing.expect(try type_(&c, &keymap, "ctrl+shift+t") == .pass);
    try testing.expect(try type_(&c, &keymap, "up") == .pass);
    // 候補がなければ、ここでも登録に入る
    try testing.expect(try type_(&c, &keymap, "Mi space qmiq enter") == .done);
    try testing.expectEqualStrings("ab c漢ミ", c.line.?.text.items);
    try testing.expect(c.insert("\r\nx"));
    try testing.expectEqualStrings("ab c漢ミx", c.line.?.text.items);
}

fn registerAndDiscard(gpa: Allocator, env: *const engine.Env, keymap: *const Keymap) !void {
    var c: Composer = .init(gpa, env);
    defer c.deinit();
    c.root.mode = .hiragana;
    for ("MiKi") |b| _ = try c.press(keymap, .fromChar(b));
    for ("Yo") |b| _ = try c.press(keymap, .fromChar(b));
    _ = try c.press(keymap, try .parse("space"));
    for ("ka") |b| _ = try c.press(keymap, .fromChar(b));
    _ = try c.press(keymap, try .parse("enter"));
    _ = try c.press(keymap, try .parse("enter"));
}

test "登録の途中でメモリ確保に失敗しても漏れない" {
    var problems: Problems = .init(testing.allocator);
    defer problems.deinit();
    var keymap: Keymap = try .load(testing.allocator, null, &problems);
    defer keymap.deinit();
    const ignore = struct {
        fn search(_: *anyopaque, _: engine.Tier, _: @import("../skk/dict.zig").Query, _: *@import("../skk/dict.zig").Candidates) Allocator.Error!void {}
        fn complete(_: *anyopaque, _: Allocator, _: []const u8, _: *std.ArrayList([]const u8)) Allocator.Error!void {}
        fn change(_: *anyopaque, _: @import("../skk/dict.zig").Query, _: @import("../skk/dict.zig").Candidate) Allocator.Error!void {}
    };
    var env: engine.Env = .{
        .table = try .init(testing.allocator, .jp, &.{}),
        .options = .{},
        .dictionary = .{ .ptr = undefined, .vtable = &.{ .search = ignore.search, .complete = ignore.complete, .learn = ignore.change, .purge = ignore.change } },
    };
    defer env.table.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, registerAndDiscard, .{ &env, &keymap });
}
