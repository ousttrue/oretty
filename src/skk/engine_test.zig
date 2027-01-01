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
const skk_app = @import("../app/skk.zig");
const Composer = @import("../app/composer.zig").Composer;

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
    \\ちょう> /超/
    \\>てき /的/
    \\だい#かい /第#1回/第#3回/第#0回/第#6回/
    \\# /#4/#2/
    \\3 /参/山/
    \\today /本日/
    \\
;

/// 実際の辞書を使い、学習と削除は記録だけする。
const FakeDictionary = struct {
    dict: dict.Dict,
    log: std.ArrayList(u8) = .empty,

    fn interface(self: *FakeDictionary) engine.Dictionary {
        return .{ .ptr = self, .vtable = &.{ .search = search, .complete = complete, .learn = learn, .purge = purge } };
    }

    fn complete(_: *anyopaque, arena: Allocator, prefix: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
        for ([_][]const u8{ "かんじ", "かんどう", "だい#かい", "だい#かい#ばん", "file", "fileめい" }) |midashi| {
            if (midashi.len > prefix.len and std.mem.startsWith(u8, midashi, prefix)) try out.append(arena, midashi);
        }
    }

    fn search(ptr: *anyopaque, tier: engine.Tier, query: dict.Query, out: *dict.Candidates) Allocator.Error!void {
        if (tier == .user) return;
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

fn fixedDate() ?@import("date.zig").Date {
    return .{ .year = 2026, .month = 12, .day = 29 };
}

const Fixture = struct {
    problems: Problems,
    keymap: Keymap,
    dictionary: FakeDictionary,
    env: engine.Env,
    composer: Composer,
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
            .today = fixedDate,
        };
        self.composer = .init(testing.allocator, &self.env);
        self.composer.root.mode = .hiragana;
        self.shell = .empty;
    }

    fn deinit(self: *Fixture) void {
        self.shell.deinit(testing.allocator);
        self.composer.deinit();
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
        const step = try self.composer.press(&self.keymap, chord);
        try self.shell.appendSlice(testing.allocator, step.commit);
        switch (step.next) {
            .done => return,
            .confirm_delete => return self.composer.deleteCandidate(),
            .pass => if (self.composer.topLine() != null) return,
            .shell, .text, .action, .accept, .cancel => unreachable, // 既定の割り当てにはない
        }
        if (skk_app.charOf(chord)) |c| {
            try self.shell.print(testing.allocator, "{u}", .{c});
        } else try self.shell.print(testing.allocator, "<{f}>", .{chord});
    }

    /// 登録中は、元の表示の後に欄を続けて書く
    fn display(self: *Fixture, out: *std.ArrayList(u8)) !void {
        const gpa = testing.allocator;
        try show(&self.composer.root, out);
        if (self.composer.levels.items.len == 0) return;
        const line = self.composer.topLine().?;
        try out.print(gpa, " {s}{s}", .{ self.composer.prompt(), line.before() });
        try show(self.composer.top(), out);
        try out.appendSlice(gpa, line.after());
    }

    fn show(e: *const Engine, out: *std.ArrayList(u8)) !void {
        const gpa = testing.allocator;
        const view = e.view();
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

    fn expect(self: *Fixture, shell: []const u8, shown: []const u8) !void {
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
        .{ "ky ctrl+h", "", "k" },
        .{ "ctrl+h", "<ctrl+h>", "" },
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
        .{ "Ka ctrl+h", "", "▽" },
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
        // 候補がなければ登録に入り、やめると見出しにつなげて▽に残す
        .{ "MiRu ctrl+g", "", "▽みる" },
    });
}

test "▼" {
    try runCases(.{}, &.{
        .{ "Kanji space ctrl+j", "漢字", "" },
        .{ "Kanji space enter", "漢字<enter>", "" },
        .{ "Kanji space ctrl+g", "", "▽かんじ" },
        .{ "Kanji space backspace", "漢", "" },
        .{ "KaKi space backspace", "掛", "" },
        .{ "Kanji space ctrl+h", "漢", "" },
        .{ "Kanji space space", "", "▼感じ" },
        .{ "Kanji space space space space ctrl+g", "", "▼幹事" },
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
        .{ "Ka space space space space space space space ctrl+g", "", "▼[千万]" },
        .{ "Ka space space space space space space x", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space ctrl+p", "", "▼四" },
        .{ "Ka space space space space space backspace", "", "▼四" },
        .{ "Ka space space space space space ctrl+h", "", "▼四" },
        .{ "Ka space space space space space a", "五", "" },
        .{ "Ka space space space space space L", "百", "" },
        .{ "Ka space space space space space space s", "万", "" },
        .{ "Ka space space space space space space d", "", "▼[千万]" },
        .{ "Ka space space space space space z", "", "▼[五六七八九十百]" },
        .{ "Ka space space space space space . ctrl+g", "", "▼[五六七八九十百]" },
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
        .{ "Miwo ctrl+g", "", "▽みを" },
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
        .{ "/ab ctrl+h", "", "▽a" },
        .{ "/ab ctrl+q", "ａｂ", "" },
        .{ "/ab enter", "ab<enter>", "" },
        .{ "/ab ctrl+g ka", "か", "" },
        .{ "/fi tab", "", "▽file" },
        .{ "/fi tab tab", "", "▽file" },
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

test "辞書登録" {
    try runCases(.{}, &.{
        // 入り方
        .{ "Mi space", "", "▽み [辞書登録] み: " },
        .{ "qMi space", "", "▽ミ [辞書登録] み: " },
        .{ "MiRu", "", "▽み*る [辞書登録] み*る: " },
        .{ "Miwo", "", "▽み [辞書登録] み: " },
        .{ "/x space", "", "▽x [辞書登録] x: " },
        .{ "Kanji space space space space", "", "▼幹事 [辞書登録] かんじ: " },
        .{ "Ka space space space space space .", "", "▼[五六七八九十百] [辞書登録] か: " },
        .{ "Ka space space space space space space space", "", "▼[千万] [辞書登録] か: " },
        // 決めると、送り仮名や句読点を付けて確定する
        .{ "Mi space qmiq enter ka", "ミか", "" },
        .{ "MiRu Kanji space enter", "漢字る", "" },
        .{ "Miwo Kanji space enter", "漢字を", "" },
        .{ "Ka space space space space space . a space enter", "あ", "" },
        // 末尾の空白は除く。空ならやめたのと同じ
        .{ "Mi space a space L space enter", "あ", "" },
        .{ "Mi space space enter", "", "▽み" },
        .{ "Kanji space space space space enter", "", "▼幹事" },
        // 登録の途中でも SKK が先に受け、使わなければ欄の編集になる
        .{ "Mi space Kanji ctrl+g", "", "▽み [辞書登録] み: " },
        .{ "Mi space Kanji space", "", "▽み [辞書登録] み: ▼漢字" },
        .{ "Mi space ab backspace backspace i", "", "▽み [辞書登録] み: い" },
        .{ "Mi space aiu left left Kanji", "", "▽み [辞書登録] み: あ▽かんじいう" },
        .{ "Mi space a up tab", "", "▽み [辞書登録] み: あ" },
        // 重ねる
        .{ "Mi space Yo space", "", "▽み [[辞書登録]] よ: " },
        .{ "Mi space a Yo space i enter", "", "▽み [辞書登録] み: あい" },
        .{ "Mi space a Yo space i enter enter", "あい", "" },
        .{ "Mi space a Yo space ctrl+g", "", "▽み [辞書登録] み: あ▽よ" },
        .{ "Mi space a Yo space ctrl+g ctrl+g ctrl+g", "", "▽み" },
    });
    for ([_][2][]const u8{
        .{ "MiRu Kanji space enter", "+かんじ//漢字 +みr/る/漢字 " },
        .{ "Mi space l;a/b enter", "+み//;a/b " },
        .{ "Mi space Yo space a enter i enter", "+よ//あ +み//あい " },
        .{ "Mi space a ctrl+g", "" },
    }) |case| {
        var f: Fixture = undefined;
        try f.init(.{});
        defer f.deinit();
        try f.press(case[0]);
        try testing.expectEqualStrings(case[1], f.dictionary.log.items);
    }
}

test "接頭辞と接尾辞" {
    try runCases(.{}, &.{
        .{ "Tyou>", "", "▼超" },
        .{ "Tyou<", "", "▼超" },
        .{ "Tyou?", "", "▼超" },
        .{ "Tyou> ctrl+g", "", "▽ちょう>" },
        .{ "Kan>", "", "▽かん> [辞書登録] かん>: " },
        .{ "Kanji space >", "漢字", "▽>" },
        .{ "Kanji space ?teki space", "漢字", "▼的" },
        .{ "Kanji space >teki space ctrl+j", "漢字的", "" },
        // ▽の直後では、変換を始めない
        .{ "Q>", "", "▽>" },
        .{ "Q<teki space", "", "▼的" },
        .{ "TaS> ctrl+g", "", "▽た>" },
        .{ "/a>", "", "▽a>" },
    });
}

test "補完" {
    try runCases(.{}, &.{
        .{ "Ka tab", "", "▽かんじ" },
        .{ "Ka tab tab", "", "▽かんどう" },
        .{ "Ka tab tab tab", "", "▽かんどう" },
        .{ "Ka tab .", "", "▽かんどう" },
        .{ "Ka tab . ,", "", "▽かんじ" },
        .{ "Ka tab , ,", "", "▽かんじ" },
        .{ "Ka tab tab shift+tab", "", "▽かんじ" },
        .{ "Kan tab", "", "▽かんじ" },
        .{ "qKa tab", "", "▽カンジ" },
        .{ "Ka tab space", "", "▼漢字" },
        .{ "Ka alt+space", "", "▼漢字" },
        // 補完の直後でなければ、文字として扱う
        .{ "Ka tab ctrl+q", "<ctrl+q>", "▽かんじ" },
        .{ "Kanji.", "", "▼漢字。" },
        .{ "Kanji tab left .", "<left>", "▼漢字。" },
        .{ "Ka shift+tab", "", "▽か" },
        .{ "Ro tab", "", "▽ろ" },
        .{ "Ro alt+space", "", "▽ろ [辞書登録] ろ: " },
        .{ "KaK tab", "", "▽か*k" },
        // 数字は、打ったものを残す
        .{ "Dai3 tab", "", "▽だい3かい" },
        .{ "Dai3 tab tab", "", "▽だい3かい" },
        .{ "Q tab", "", "▽かんじ" },
    });
}

test "数値変換" {
    try runCases(.{}, &.{
        .{ "Dai3kai space", "", "▼第３回" },
        .{ "Dai12kai space space", "", "▼第十二回" },
        .{ "Dai12kai space space space ctrl+j", "第12回", "" },
        .{ "Dai3kai space ctrl+g", "", "▽だい3かい" },
        // そのままの見出しが先。同じ語になる候補は1つにする
        .{ "Q3 space", "", "▼参" },
        .{ "Q3 space space space", "", "▼三" },
        .{ "Q3 space space space space", "", "▼三 [辞書登録] #: " },
        .{ "Q12 space", "", "▼12" },
        .{ "Q3en space", "", "▽3えん [辞書登録] #えん: " },
        .{ "Q12en space l#3 ctrl+j Kanji space enter", "十二漢字", "" },
        .{ "Q3en space l#7 enter", "#7", "" },
    });
    for ([_][2][]const u8{
        .{ "Dai3kai space ctrl+j", "+だい#かい//第#1回 " },
        .{ "Dai3kai space X", "-だい#かい/第#1回 " },
        .{ "Q3 space space ctrl+j", "+3//山 " },
        .{ "Q3en space l#1x enter", "+#えん//#1x " },
    }) |case| {
        var f: Fixture = undefined;
        try f.init(.{});
        defer f.deinit();
        try f.press(case[0]);
        try testing.expectEqualStrings(case[1], f.dictionary.log.items);
    }
}

test "日付" {
    try runCases(.{}, &.{
        .{ "@", "", "▼令和８年１２月２９日(火)" },
        .{ "@ space ctrl+j", "2026-12-29", "" },
        .{ "n@ space enter", "ん2026-12-29<enter>", "" },
        .{ "Q@", "", "▼令和８年１２月２９日(火)" },
        .{ "Ka@", "", "▽か@" },
        .{ "Kanji space @", "漢字", "▼令和８年１２月２９日(火)" },
        .{ "@ ctrl+g", "", "▽today" },
        .{ "/today space", "", "▼本日" },
        .{ "l@", "@", "" },
    });
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try f.press("@ ctrl+j");
    try testing.expectEqualStrings("", f.dictionary.log.items); // 明日には古くなる
}

test "文字コード" {
    const ask = "文字コード (16-1 / 3021 / U+4E9C): ";
    try runCases(.{}, &.{
        .{ "\\", "", " " ++ ask },
        .{ "\\16-1 enter ka", "亜か", "" },
        .{ "n\\3021 enter", "ん亜", "" },
        .{ "\\U+3042 enter", "あ", "" },
        .{ "\\U+0A enter", "", "" },
        .{ "\\99-99 enter", "", "" },
        .{ "\\ ctrl+g", "", "" },
        .{ "\\ enter", "", "" },
        .{ "Ka\\16-1 enter", "", "▽か亜" },
        .{ "Kanji space \\16-1 enter", "漢字亜", "" },
        .{ "Mi space \\16-1 enter enter", "亜", "" },
    });
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try f.press("\\zz enter");
    try testing.expectEqual(engine.Notice.invalid_code, f.composer.top().view().notice);
}

test "登録は重ねすぎると断る" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    for (0..Composer.max_levels) |_| try f.press("Mi space");
    try testing.expectEqual(Composer.max_levels, f.composer.levels.items.len);
    try f.press("Mi space");
    try testing.expectEqual(Composer.max_levels, f.composer.levels.items.len);
    try testing.expectEqual(engine.Notice.too_deep, f.composer.top().view().notice);
    try testing.expectEqualStrings("み", f.composer.top().view().midashi);
}

test "知らせ、注釈、入切" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try f.press("Mi /");
    try testing.expectEqual(engine.Notice.already_preedit, f.composer.top().view().notice);
    try f.press("ctrl+g Kanji space");
    try testing.expectEqual(engine.Notice.none, f.composer.top().view().notice);
    try testing.expectEqualStrings("kanji", f.composer.top().view().candidate.?.annotation);

    // 切るときは確定する
    _ = try f.composer.top().feed(.{ .action = .@"skk.toggle" });
    try testing.expectEqual(null, f.composer.top().context());
    try testing.expect(!(try f.composer.top().feed(.{ .char = 'K' })).consumed);
    try testing.expect((try f.composer.top().feed(.{ .action = .@"skk.toggle" })).consumed);
    try testing.expect(f.composer.top().context() == .@"skk.kana");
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
        "q",         "/",         "@",      "\\",        "3",     ">",
    };
    var f: Fixture = undefined;
    try f.init(.{ .jisx0201 = true });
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
    for ("Kan") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.complete" });
    for ("3") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.affix" });
    _ = try e.feed(.{ .action = .@"skk.insert_date" });
    _ = try e.feed(.{ .action = .@"skk.input_by_code" });
    _ = try e.answer("U+3042");
    _ = try e.feed(.{ .action = .@"skk.cancel" });
    _ = try e.feed(.{ .action = .@"skk.toggle_halfwidth_kana" });
    for ("gaKaKu") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.cancel" });
    _ = try e.feed(.{ .action = .@"skk.toggle_halfwidth_kana" });
}

test "半角カナ" {
    try runCases(.{ .jisx0201 = true }, &.{
        .{ "ctrl+q gakkou,pa-thi-.", "ｶﾞｯｺｳ､ﾊﾟｰﾃｨｰ｡", "" },
        .{ "ctrl+q [n] z/ vu ?", "｢ﾝ｣･ｳﾞ?", "" },
        // もう一度押すか、q でひらがなに戻る
        .{ "ctrl+q ka ctrl+q ka", "ｶか", "" },
        .{ "ctrl+q ka q ka", "ｶか", "" },
        .{ "q ka ctrl+q ka q ka", "カｶか", "" },
        // 打ちかけの n は、切り替える前に確定する
        .{ "ctrl+q kan ctrl+q a", "ｶﾝあ", "" },
        // ▽では、見出しを半角カナにして確定する。モードは変わらない
        .{ "Gakkou ctrl+q a", "ｶﾞｯｺｳあ", "" },
        .{ "q Kan ctrl+q a", "ｶﾝア", "" },
        .{ "ctrl+q Kan q a", "ｶﾝｱ", "" },
        // 変換はひらがなの見出しで探す
        .{ "ctrl+q Kanji", "", "▽ｶﾝｼﾞ" },
        .{ "ctrl+q Kanji space", "", "▼漢字" },
        .{ "ctrl+q Kanji space ctrl+g", "", "▽ｶﾝｼﾞ" },
        .{ "ctrl+q Kanji space ctrl+j a", "漢字ｱ", "" },
        .{ "ctrl+q Kanji space ctrl+q a", "漢字あ", "" },
        .{ "Kanji space ctrl+q a", "漢字ｱ", "" },
        .{ "ctrl+q KaKu", "", "▼描ｸ" },
        .{ "ctrl+q Kanji,", "", "▼漢字､" },
        .{ "ctrl+q Kan tab", "", "▽ｶﾝｼﾞ" },
        // 濁点は1文字として消える
        .{ "ctrl+q Kanji backspace", "", "▽ｶﾝｼ" },
        // 英字と全角英数へ移ると、次はひらがな
        .{ "ctrl+q l a ctrl+j a", "aあ", "" },
        .{ "ctrl+q /file space ctrl+j a", "ファイルあ", "" },
    });
    // 使わない設定なら、キーはシェルへ届く
    try runCases(.{}, &.{
        .{ "ctrl+q ka", "<ctrl+q>か", "" },
        .{ "Ka ctrl+q", "<ctrl+q>", "▽か" },
        .{ "Kanji space ctrl+q", "<ctrl+q>", "▼漢字" },
    });
}

test "メモリ確保に失敗しても漏れない" {
    const nothing: engine.Dictionary = .{ .ptr = undefined, .vtable = &.{
        .search = struct {
            fn search(_: *anyopaque, _: engine.Tier, _: dict.Query, out: *dict.Candidates) Allocator.Error!void {
                try out.addBody("/候補/#4#3/", .{ .section = .okuri_nasi, .midashi = "" });
            }
        }.search,
        .complete = struct {
            fn complete(_: *anyopaque, arena: Allocator, _: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
                try out.append(arena, "かんじ");
            }
        }.complete,
        .learn = ignore,
        .purge = ignore,
    } };
    var env: engine.Env = .{ .table = try .init(testing.allocator, .jp, &.{}), .options = .{ .jisx0201 = true }, .dictionary = nothing, .today = fixedDate };
    defer env.table.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, feedAndDiscard, .{&env});
}

fn ignore(_: *anyopaque, _: dict.Query, _: dict.Candidate) Allocator.Error!void {}
