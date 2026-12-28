//! キー列を本物の keymap に通し、シェルに届く文字列と画面の表示を比べる。
//! CLAUDE.md 7章の表に対応する。

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const dict = @import("dict.zig");
const romaji = @import("romaji.zig");
const engine = @import("engine.zig");
const Engine = engine.Engine;
const Keymap = @import("../app/keymap.zig").Keymap;
const Chord = @import("../app/keymap.zig").Chord;
const Problems = @import("../app/problems.zig").Problems;

const dictionary_text =
    \\;; okuri-ari entries.
    \\あるk /歩/
    \\かk /書/掛/欠/[く/描/]/
    \\たs /足/
    \\かんj /感/
    \\;; okuri-nasi entries.
    \\かんじ /漢字;kanji/感じ/幹事/
    \\か /一/二/三/四/五/六/七/八/九/十/百/千/万/
    \\ね /根/
    \\あ /亜/
    \\file /ファイル/
    \\
;

/// 実際の辞書を使い、学習と削除は記録だけする。
const FakeDictionary = struct {
    dict: dict.Dict,
    log: std.ArrayList(u8) = .empty,

    fn interface(self: *FakeDictionary) engine.Dictionary {
        return .{ .ptr = self, .vtable = &.{ .search = search, .learn = learn, .purge = purge } };
    }

    fn search(ptr: *anyopaque, query: dict.Query, out: *dict.Candidates) Allocator.Error!void {
        const self: *FakeDictionary = @ptrCast(@alignCast(ptr));
        try self.dict.search(query, out);
    }

    fn learn(ptr: *anyopaque, query: dict.Query, candidate: dict.Candidate) Allocator.Error!void {
        const self: *FakeDictionary = @ptrCast(@alignCast(ptr));
        try self.log.print(testing.allocator, "+{s}/{s}/{s} ", .{ query.midashi, query.okuri orelse "", candidate.word });
    }

    fn purge(ptr: *anyopaque, query: dict.Query, candidate: dict.Candidate) Allocator.Error!void {
        const self: *FakeDictionary = @ptrCast(@alignCast(ptr));
        try self.log.print(testing.allocator, "-{s}/{s} ", .{ query.midashi, candidate.word });
    }
};

const Fixture = struct {
    problems: Problems,
    keymap: Keymap,
    dictionary: FakeDictionary,
    env: engine.Env,
    engine: Engine,
    /// シェルに届いたもの。文字以外のキーは `<enter>` のように書く
    shell: std.ArrayList(u8) = .empty,

    fn init(self: *Fixture, options: engine.Options) !void {
        self.problems = .init(testing.allocator);
        self.keymap = try .load(testing.allocator, null, &self.problems);
        self.dictionary = .{ .dict = try .parse(testing.allocator, dictionary_text) };
        self.env = .{
            .table = try .init(testing.allocator, .jp, &.{}),
            .options = options,
            .dictionary = self.dictionary.interface(),
        };
        self.engine = .init(testing.allocator, &self.env);
        self.engine.mode = .hiragana;
        self.shell = .empty;
    }

    fn deinit(self: *Fixture) void {
        self.shell.deinit(testing.allocator);
        self.engine.deinit();
        self.env.table.deinit();
        self.dictionary.log.deinit(testing.allocator);
        self.dictionary.dict.deinit(testing.allocator);
        self.keymap.deinit();
        self.problems.deinit();
    }

    /// 空白で区切ったキー列。`space` や `ctrl+j` はそのキー、それ以外は1文字ずつ打つ。
    fn press(self: *Fixture, keys: []const u8) !void {
        var it = std.mem.tokenizeScalar(u8, keys, ' ');
        while (it.next()) |token| {
            if (Chord.parse(token)) |chord| {
                try self.pressChord(chord);
            } else |_| {
                var chars = (try std.unicode.Utf8View.init(token)).iterator();
                while (chars.nextCodepoint()) |c| try self.pressChord(.fromChar(c));
            }
        }
    }

    fn pressChord(self: *Fixture, chord: Chord) !void {
        const plain = std.meta.eql(chord.mods, .{});
        const char: ?u21 = switch (chord.key) {
            .char => |c| if (plain) c else null,
            .named => |named| if (plain and named == .space) ' ' else null,
        };
        var input: engine.Input = .{ .char = char };
        if (self.engine.context()) |context| {
            if (self.keymap.get(context, chord)) |binding| switch (binding) {
                .action => |action| input.action = action,
                .none => return,
                .send_text, .pass => unreachable, // 既定値の SKK の文脈にはない
            };
        }
        const result = try self.engine.feed(input);
        try self.shell.appendSlice(testing.allocator, result.commit);
        if (result.request == .confirm_delete) try self.engine.deleteCandidate();
        if (result.consumed) return;
        if (char) |c| {
            try self.shell.print(testing.allocator, "{u}", .{c});
        } else try self.shell.print(testing.allocator, "<{f}>", .{chord});
    }

    fn display(self: *const Fixture, out: *std.ArrayList(u8)) !void {
        const gpa = testing.allocator;
        const view = self.engine.view();
        switch (view.state) {
            .direct => {},
            .preedit => {
                try out.print(gpa, "▽{s}", .{view.midashi});
                if (view.okuri_started) try out.print(gpa, "*{s}", .{view.okuri});
            },
            .select => try out.print(gpa, "▼{s}{s}{s}", .{ view.candidate.?.word, view.okuri, view.suffix }),
            .list => {
                try out.appendSlice(gpa, "▼[");
                for (view.page) |c| try out.appendSlice(gpa, c.word);
                try out.print(gpa, "]{s}{s}", .{ view.okuri, view.suffix });
            },
        }
        try out.appendSlice(gpa, view.pending);
    }

    fn expect(self: *const Fixture, shell: []const u8, shown: []const u8) !void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        try self.display(&out);
        try testing.expectEqualStrings(shell, self.shell.items);
        try testing.expectEqualStrings(shown, out.items);
    }
};

const Case = struct { []const u8, []const u8, []const u8 };

/// 各行は { キー列, シェルに届くもの, 画面の未確定文字列 }。ひらがなモードから始める。
fn runCases(options: engine.Options, cases: []const Case) !void {
    for (cases) |case| {
        var f: Fixture = undefined;
        try f.init(options);
        defer f.deinit();
        errdefer std.debug.print("キー列: {s}\n", .{case[0]});
        try f.press(case[0]);
        try f.expect(case[1], case[2]);
    }
}

test "■" {
    try runCases(.{}, &.{
        .{ "kana", "かな", "" },
        .{ "ky", "", "ky" },
        .{ "ctrl+j", "", "" },
        .{ "n ctrl+j", "ん", "" },
        .{ "a enter", "あ<enter>", "" },
        .{ "n enter", "ん<enter>", "" },
        .{ "n left", "ん<left>", "" },
        .{ "k ctrl+g", "", "" },
        .{ "ctrl+g", "<ctrl+g>", "" },
        .{ "ky backspace", "", "k" },
        .{ "backspace", "<backspace>", "" },
        .{ "a space", "あ ", "" },
        .{ "xa ctrl+p", "ぁ<ctrl+p>", "" },
        .{ "X", "X", "" },
        .{ "qkaqka", "カか", "" },
        .{ "lka", "ka", "" },
        .{ "Lka1 space", "ｋａ１\u{3000}", "" },
        .{ "/", "", "▽" },
        .{ "Q", "", "▽" },
        .{ "Ka", "", "▽か" },
        .{ "kAnji", "", "▽かんじ" },
        .{ "nA", "ん", "▽あ" },
        .{ ">?", ">？", "" },
        .{ "tab", "<tab>", "" },
        .{ ".,", "。、", "" },
        .{ "alt+space", "<alt+space>", "" },
        .{ "ctrl+q", "<ctrl+q>", "" },
        // z の後は、操作ではなくローマ字
        .{ "zlz/zLz space", "→・⇒\u{3000}", "" },
    });
}

test "▽" {
    try runCases(.{}, &.{
        .{ "Kanji ctrl+j", "かんじ", "" },
        .{ "Kan ctrl+j", "かん", "" },
        .{ "Kanji enter", "かんじ<enter>", "" },
        .{ "Kanji ctrl+g", "", "" },
        .{ "Kanj backspace", "", "▽かん" },
        .{ "Kaky backspace", "", "▽かk" },
        .{ "Kanji backspace", "", "▽かん" },
        .{ "Ka backspace", "", "▽" },
        .{ "Ka backspace backspace", "", "" },
        .{ "Kanji space", "", "▼漢字" },
        .{ "Q space", "", "" },
        .{ "Axa", "", "▽あぁ" },
        .{ "AX", "", "▽あX" },
        .{ "Kanaq", "カナ", "" },
        .{ "KanaqKana", "カナ", "▽かな" },
        .{ "qKanaq", "かな", "" },
        .{ "Kanjilka", "かんじka", "" },
        .{ "KanjiLa", "かんじａ", "" },
        .{ "Ka/", "", "▽か" },
        .{ "KaQ", "か", "▽" },
        .{ "Ka tab", "", "▽か" },
        .{ "Ka alt+space", "", "▽か" },
        .{ "Ka left", "<left>", "▽か" },
        .{ "Azl", "", "▽あ→" },
    });
}

test "送り仮名" {
    try runCases(.{}, &.{
        .{ "KaK", "", "▽か*k" },
        .{ "KaKu", "", "▼描く" },
        .{ "KaKu space", "", "▼書く" },
        .{ "KaKi ctrl+j", "書き", "" },
        .{ "KaKi ctrl+g", "", "▽かき" },
        .{ "KaK backspace", "", "▽か" },
        // 促音は、どちらの打ち方でも同じ
        .{ "TaSSi", "", "▼足っし" },
        .{ "TasSi", "", "▼足っし" },
        .{ "TaSs", "", "▽た*っs" },
        // 子音はかなで決まる。zi と打っても見出しは「かんj」
        .{ "KanZi", "", "▼感じ" },
        .{ "KanJi", "", "▼感じ" },
        // Shift が遅れても早くても
        .{ "AruKu", "", "▼歩く" },
        .{ "ArukU", "", "▼歩く" },
        .{ "NE", "", "▽ね" },
        .{ "NEko", "", "▽ねこ" },
        // 数字の直後は送り仮名にしない
        .{ "Q1Ka", "", "▽1か" },
        // カタカナモードでも、ひらがなの見出しで探す
        .{ "qKaKu", "", "▼描ク" },
        .{ "qKanji space", "", "▼漢字" },
        .{ "qKanji space ctrl+g", "", "▽カンジ" },
        // 候補がなければ、見出しにつなげて▽に残す
        .{ "MiRu", "", "▽みる" },
    });
}

test "▼" {
    try runCases(.{}, &.{
        .{ "Kanji space ctrl+j", "漢字", "" },
        .{ "Kanji space enter", "漢字<enter>", "" },
        .{ "Kanji space ctrl+g", "", "▽かんじ" },
        .{ "Kanji space backspace", "漢", "" },
        .{ "KaKi space backspace", "掛", "" },
        .{ "Kanji space space", "", "▼感じ" },
        .{ "Kanji space space space space", "", "▼幹事" },
        .{ "Kanji space space x", "", "▼漢字" },
        .{ "Kanji space x", "", "▽かんじ" },
        .{ "Kanji space ctrl+p", "", "▽かんじ" },
        .{ "Kanji space X", "", "" },
        .{ "Kanji space qka", "漢字カ", "" },
        .{ "Kanji space la", "漢字a", "" },
        .{ "Kanji space La", "漢字ａ", "" },
        .{ "Kanji space /a", "漢字", "▽a" },
        .{ "Kanji space Q", "漢字", "▽" },
        .{ "Kanji space Ka", "漢字", "▽か" },
        .{ "Kanji space k", "漢字", "k" },
        .{ "Kanji space ka", "漢字か", "" },
        .{ "Kanji space 1", "漢字1", "" },
        .{ "Kanji space .", "漢字。", "" },
        .{ "Kanji space tab", "<tab>", "▼漢字" },
    });
}

test "候補一覧" {
    try runCases(.{}, &.{
        .{ "Ka space space space space", "", "▼四" },
        .{ "Ka space space space space space", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space space", "", "▼[千万]" },
        .{ "Ka space space space space space space space", "", "▼[千万]" },
        .{ "Ka space space space space space space x", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space ctrl+p", "", "▼四" },
        .{ "Ka space space space space space backspace", "", "▼四" },
        .{ "Ka space space space space space a", "五", "" },
        .{ "Ka space space space space space L", "百", "" },
        .{ "Ka space space space space space space s", "万", "" },
        .{ "Ka space space space space space space d", "", "▼[千万]" },
        .{ "Ka space space space space space z", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space .", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space enter ctrl+j", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space ctrl+g", "", "▽か" },
    });
    try runCases(.{ .show_candidates_nth = 1, .candidate_keys = "12" }, &.{
        .{ "Kanji space", "", "▼[漢字感じ]" },
        .{ "Kanji space space", "", "▼[幹事]" },
        .{ "Kanji space x", "", "▽かんじ" },
        .{ "Kanji space 2", "感じ", "" },
    });
}

test "自動で始まる変換" {
    try runCases(.{}, &.{
        .{ "Kanjiwo", "", "▼漢字を" },
        .{ "Kanjiwo ctrl+j", "漢字を", "" },
        .{ "Kanji.", "", "▼漢字。" },
        .{ "Kanji]", "", "▼漢字」" },
        .{ "Kanjiwo space", "", "▼感じを" },
        .{ "Kanjiwo ctrl+g", "", "▽かんじを" },
        .{ "Wo", "", "▽を" },
        .{ "Miwo", "", "▽みを" },
    });
    try runCases(.{ .auto_start_henkan = false }, &.{
        .{ "Kanjiwo", "", "▽かんじを" },
    });
}

test "abbrev" {
    try runCases(.{}, &.{
        .{ "/file", "", "▽file" },
        .{ "/file space", "", "▼ファイル" },
        .{ "/file space ctrl+g X", "", "▽fileX" },
        .{ "/file space ka", "ファイルか", "" },
        .{ "/a.l ctrl+j ka", "a.lか", "" },
        .{ "/ab backspace", "", "▽a" },
        .{ "/ab ctrl+q", "ａｂ", "" },
        .{ "/ab enter", "ab<enter>", "" },
        .{ "/ab ctrl+g ka", "か", "" },
        .{ "/ab tab", "", "▽ab" },
        .{ "q/file ctrl+j ka", "fileカ", "" },
    });
}

test "ascii と全角英数" {
    try runCases(.{}, &.{
        .{ "l enter ctrl+c a", "<enter><ctrl+c>a", "" },
        .{ "l space / Q", " /Q", "" },
        .{ "l ctrl+j ka", "か", "" },
        .{ "ql ctrl+j ka", "か", "" },
        .{ "L~! ctrl+j ka", "～！か", "" },
        .{ "La ctrl+q ka", "ａカ", "" },
        .{ "L enter", "<enter>", "" },
    });
}

test "設定で変わる動作" {
    try runCases(.{ .egg_like_newline = true }, &.{
        .{ "Kanji space enter", "漢字", "" },
        .{ "Kanji enter", "かんじ", "" },
        .{ "a enter", "あ<enter>", "" },
    });
    try runCases(.{ .delete_implies_kakutei = false }, &.{
        .{ "Kanji space space backspace", "", "▼漢字" },
        .{ "Kanji space backspace", "", "▽かんじ" },
    });
    try runCases(.{ .henkan_point_keys = "K" }, &.{
        .{ "A", "A", "" },
        .{ "Ka", "", "▽か" },
    });
}

test "学習と削除を辞書に伝える" {
    for ([_][2][]const u8{
        .{ "Kanji space space ctrl+j", "+かんじ//感じ " },
        .{ "qKaKu ctrl+j", "+かk/く/描 " },
        .{ "Kanjiwo ka", "+かんじ//漢字 " },
        .{ "Kanji space backspace", "+かんじ//漢字 " },
        .{ "Kanji ctrl+j Kanji space ctrl+g ctrl+g", "" },
        .{ "Kanji space space X", "-かんじ/感じ " },
        .{ "/file space a", "+file//ファイル " },
        .{ "Ka space space space space space s", "+か//六 " },
    }) |case| {
        var f: Fixture = undefined;
        try f.init(.{});
        defer f.deinit();
        try f.press(case[0]);
        try testing.expectEqualStrings(case[1], f.dictionary.log.items);
    }
}

test "知らせ、注釈、入切" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try f.press("Mi space");
    try testing.expectEqual(engine.Notice.no_candidate, f.engine.view().notice);
    try f.press("/");
    try testing.expectEqual(engine.Notice.already_preedit, f.engine.view().notice);
    try f.press("ctrl+g Kanji space");
    try testing.expectEqual(engine.Notice.none, f.engine.view().notice);
    try testing.expectEqualStrings("kanji", f.engine.view().candidate.?.annotation);
    try f.press("space space space");
    try testing.expectEqual(engine.Notice.no_more_candidate, f.engine.view().notice);

    // 切るときは確定する
    _ = try f.engine.feed(.{ .action = .@"skk.toggle" });
    try testing.expectEqual(null, f.engine.context());
    try testing.expect(!(try f.engine.feed(.{ .char = 'K' })).consumed);
    try testing.expect((try f.engine.feed(.{ .action = .@"skk.toggle" })).consumed);
    try testing.expect(f.engine.context() == .@"skk.kana");
}

test "起動直後は ascii" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const fresh: Engine = .init(testing.allocator, &f.env);
    try testing.expect(fresh.context() == .@"skk.ascii");
}

test "どんなキー列でも落ちず、UTF-8 が壊れない" {
    const keys = [_][]const u8{
        "ctrl+j",    "enter",     "ctrl+g", "backspace", "space", "space", "space", "ctrl+p", "ctrl+q", "tab",
        "shift+tab", "alt+space", "left",   "K",         "A",     "a",     "i",
        "あ",
        "q",         "/",
    };
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    for (0..30_000) |_| {
        const chord: Chord = if (random.boolean())
            try .parse(keys[random.uintLessThan(usize, keys.len)])
        else
            .fromChar(random.intRangeAtMost(u8, ' ', '~'));
        try f.pressChord(chord);
        var shown: std.ArrayList(u8) = .empty;
        defer shown.deinit(testing.allocator);
        try f.display(&shown);
        try testing.expect(std.unicode.utf8ValidateSlice(shown.items));
    }
    try testing.expect(std.unicode.utf8ValidateSlice(f.shell.items));
}

fn feedAndDiscard(gpa: Allocator, env: *const engine.Env) !void {
    var e: Engine = .init(gpa, env);
    defer e.deinit();
    e.mode = .katakana;
    for ("KaKu") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.cancel" });
    _ = try e.feed(.{ .action = .@"skk.toggle_kana" });
    for ("Kanjiwo") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.kakutei" });
}

test "メモリ確保に失敗しても漏れない" {
    const nothing: engine.Dictionary = .{ .ptr = undefined, .vtable = &.{
        .search = struct {
            fn search(_: *anyopaque, _: dict.Query, out: *dict.Candidates) Allocator.Error!void {
                try out.addBody("/候補/", .{ .section = .okuri_nasi, .midashi = "" });
            }
        }.search,
        .learn = ignore,
        .purge = ignore,
    } };
    var env: engine.Env = .{ .table = try .init(testing.allocator, .jp, &.{}), .options = .{}, .dictionary = nothing };
    defer env.table.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, feedAndDiscard, .{&env});
}

fn ignore(_: *anyopaque, _: dict.Query, _: dict.Candidate) Allocator.Error!void {}
