//! ローマ字かな変換。
//!
//! 打った文字を溜め、規則に合ったところでかなを出す。SKK のモードや変換は知らない。
//! 大文字を小文字に直すのも、`l` や `q` などの操作を分けるのも、呼び出し側の仕事。

const std = @import("std");
const Allocator = std.mem.Allocator;
const kana = @import("kana.zig");
const Kana = kana.Kana;

/// 規則の入力の最大長
pub const max_input = 16;

pub const Kutouten = enum {
    /// 。、
    jp,
    /// ．，
    en,
    /// 。，
    @"jp-en",
    /// ．、
    @"en-jp",

    fn kuten(self: Kutouten) []const u8 {
        return switch (self) {
            .jp, .@"jp-en" => "。",
            .en, .@"en-jp" => "．",
        };
    }

    fn touten(self: Kutouten) []const u8 {
        return switch (self) {
            .jp, .@"en-jp" => "、",
            .en, .@"jp-en" => "，",
        };
    }
};

/// 設定の `[skk.romaji]` の1行
pub const UserRule = struct {
    input: []const u8,
    output: []const u8,
};

const Rule = struct {
    input: []const u8,
    hiragana: []const u8,
    /// null ならひらがなから変換する
    katakana: ?[]const u8 = null,
    /// 次の入力として残す文字。`kk` なら `っ` を出して `k` を残す。
    /// 必ず `input` より短い。同じ長さを許すと変換が終わらなくなる。
    next: []const u8 = "",
};

/// 子音と、それに a i u e o を続けたときのかな。`-` は規則なし。
const rows = [_]struct { []const u8, []const u8 }{
    .{ "", "あ い う え お" },
    .{ "b", "ば び ぶ べ ぼ" },
    .{ "by", "びゃ びぃ びゅ びぇ びょ" },
    .{ "ch", "ちゃ ち ちゅ ちぇ ちょ" },
    .{ "cy", "ちゃ ちぃ ちゅ ちぇ ちょ" },
    .{ "d", "だ ぢ づ で ど" },
    .{ "dh", "でゃ でぃ でゅ でぇ でょ" },
    .{ "dy", "ぢゃ ぢぃ ぢゅ ぢぇ ぢょ" },
    .{ "f", "ふぁ ふぃ ふ ふぇ ふぉ" },
    .{ "fy", "ふゃ ふぃ ふゅ ふぇ ふょ" },
    .{ "g", "が ぎ ぐ げ ご" },
    .{ "gy", "ぎゃ ぎぃ ぎゅ ぎぇ ぎょ" },
    .{ "h", "は ひ ふ へ ほ" },
    .{ "hy", "ひゃ ひぃ ひゅ ひぇ ひょ" },
    .{ "j", "じゃ じ じゅ じぇ じょ" },
    .{ "jy", "じゃ じぃ じゅ じぇ じょ" },
    .{ "k", "か き く け こ" },
    .{ "ky", "きゃ きぃ きゅ きぇ きょ" },
    .{ "m", "ま み む め も" },
    .{ "my", "みゃ みぃ みゅ みぇ みょ" },
    .{ "n", "な に ぬ ね の" },
    .{ "ny", "にゃ にぃ にゅ にぇ にょ" },
    .{ "p", "ぱ ぴ ぷ ぺ ぽ" },
    .{ "py", "ぴゃ ぴぃ ぴゅ ぴぇ ぴょ" },
    .{ "r", "ら り る れ ろ" },
    .{ "ry", "りゃ りぃ りゅ りぇ りょ" },
    .{ "s", "さ し す せ そ" },
    .{ "sh", "しゃ し しゅ しぇ しょ" },
    .{ "sy", "しゃ しぃ しゅ しぇ しょ" },
    .{ "t", "た ち つ て と" },
    .{ "th", "てぁ てぃ てゅ てぇ てょ" },
    .{ "ts", "- - つ - -" },
    .{ "ty", "ちゃ ちぃ ちゅ ちぇ ちょ" },
    .{ "v", "う゛ぁ う゛ぃ う゛ う゛ぇ う゛ぉ" },
    .{ "w", "わ うぃ う うぇ を" },
    .{ "x", "ぁ ぃ ぅ ぇ ぉ" },
    .{ "xt", "- - っ - -" },
    .{ "xts", "- - っ - -" },
    .{ "xw", "ゎ ゐ - ゑ -" },
    .{ "xy", "ゃ - ゅ - ょ" },
    .{ "y", "や - ゆ いぇ よ" },
    .{ "z", "ざ じ ず ぜ ぞ" },
    .{ "zy", "じゃ じぃ じゅ じぇ じょ" },
};

const singles = [_]Rule{
    .{ .input = "n", .hiragana = "ん" },
    .{ .input = "nn", .hiragana = "ん" },
    .{ .input = "n'", .hiragana = "ん" },
    .{ .input = "mm", .hiragana = "ん", .next = "m" },
    // ひらがなの小さい「か」「け」は使われないので、普通の字にする
    .{ .input = "xka", .hiragana = "か", .katakana = "ヵ" },
    .{ .input = "xke", .hiragana = "け", .katakana = "ヶ" },

    .{ .input = "-", .hiragana = "ー" },
    .{ .input = ":", .hiragana = "：" },
    .{ .input = ";", .hiragana = "；" },
    .{ .input = "?", .hiragana = "？" },
    .{ .input = "[", .hiragana = "「" },
    .{ .input = "]", .hiragana = "」" },

    .{ .input = "zh", .hiragana = "←" },
    .{ .input = "zj", .hiragana = "↓" },
    .{ .input = "zk", .hiragana = "↑" },
    .{ .input = "zl", .hiragana = "→" },
    .{ .input = "z-", .hiragana = "〜" },
    .{ .input = "z,", .hiragana = "‥" },
    .{ .input = "z.", .hiragana = "…" },
    .{ .input = "z/", .hiragana = "・" },
    .{ .input = "z[", .hiragana = "『" },
    .{ .input = "z]", .hiragana = "』" },
    .{ .input = "z{", .hiragana = "【" },
    .{ .input = "z}", .hiragana = "】" },
    .{ .input = "z(", .hiragana = "（" },
    .{ .input = "z)", .hiragana = "）" },
    .{ .input = "z ", .hiragana = "\u{3000}" },
    .{ .input = "z*", .hiragana = "※" },
    .{ .input = "z0", .hiragana = "○" },
    .{ .input = "z@", .hiragana = "◎" },
    .{ .input = "z:", .hiragana = "゜" },
    .{ .input = "z;", .hiragana = "゛" },
    .{ .input = "zL", .hiragana = "⇒" },
    .{ .input = "zn", .hiragana = "ー" },
};

/// 重ねると `っ` になる子音。`n` と `m` は `ん` なので含まない。
const doubled = "bcdfghjkprstvwxyz";

pub const Table = struct {
    arena: std.heap.ArenaAllocator,
    rules: std.array_hash_map.String(Rule) = .empty,

    /// `user` は既定の規則に追加・上書きする。各 `input` は1文字以上 `max_input` 以下。
    /// 結果は `user` を参照しない。
    pub fn init(gpa: Allocator, kutouten: Kutouten, user: []const UserRule) Allocator.Error!Table {
        var self: Table = .{ .arena = .init(gpa) };
        errdefer self.deinit();
        const a = self.arena.allocator();

        for (rows) |row| {
            const consonant, const line = row;
            var it = std.mem.splitScalar(u8, line, ' ');
            for ("aiueo") |vowel| {
                const text = it.next().?;
                if (std.mem.eql(u8, text, "-")) continue;
                try self.add(.{ .input = try std.mem.concat(a, u8, &.{ consonant, &.{vowel} }), .hiragana = text });
            }
        }
        for (0..doubled.len) |i| {
            const c = doubled[i..][0..1];
            try self.add(.{ .input = try std.mem.concat(a, u8, &.{ c, c }), .hiragana = "っ", .next = c });
        }
        for (singles) |rule| try self.add(rule);
        try self.add(.{ .input = ".", .hiragana = kutouten.kuten() });
        try self.add(.{ .input = ",", .hiragana = kutouten.touten() });

        for (user) |rule| {
            std.debug.assert(rule.input.len > 0 and rule.input.len <= max_input);
            try self.add(.{ .input = try a.dupe(u8, rule.input), .hiragana = try a.dupe(u8, rule.output) });
        }
        return self;
    }

    pub fn deinit(self: *Table) void {
        self.arena.deinit();
        self.* = undefined;
    }

    fn add(self: *Table, rule: Rule) Allocator.Error!void {
        std.debug.assert(rule.next.len < rule.input.len);
        try self.rules.put(self.arena.allocator(), rule.input, rule);
    }

    /// `text` で始まり、`text` より長い規則があるか。
    /// 規則は数百件で、呼ばれるのは1打鍵に数回なので、順に見るだけで足りる。
    fn hasLonger(self: *const Table, text: []const u8) bool {
        for (self.rules.keys()) |input| {
            if (input.len > text.len and std.mem.startsWith(u8, input, text)) return true;
        }
        return false;
    }
};

pub const Converter = struct {
    table: *const Table,
    buf: [max_input]u8 = undefined,
    len: usize = 0,

    /// まだかなになっていないローマ字。画面に出す。
    pub fn pending(self: *const Converter) []const u8 {
        return self.buf[0..self.len];
    }

    /// 溜めている文字に `c` を続けると規則に合うか。
    /// `zl`（→）のように、単独なら操作になるキーをローマ字として扱うかの判定に使う。
    pub fn continues(self: *const Converter, c: u21) bool {
        return self.len > 0 and self.canExtend(c);
    }

    /// 1文字を受け取り、決まった分のかなを `out` に足す。規則にない文字はそのまま足す。
    /// 溜めていた文字が規則に合わなくなったら捨てる（`kt` なら `k` を捨てて `t` を残す）。
    pub fn feed(self: *Converter, gpa: Allocator, c: u21, mode: Kana, out: *std.ArrayList(u8)) Allocator.Error!void {
        while (!self.canExtend(c)) {
            if (self.len == 0) return kana.appendCodepoint(gpa, out, c);
            // 溜めている文字は必ず短くなるので、この繰り返しは終わる
            try self.settle(gpa, mode, out);
        }
        self.buf[self.len] = @intCast(c);
        self.len += 1;
        if (!self.table.hasLonger(self.pending())) try self.settle(gpa, mode, out);
    }

    /// 入力を区切る。`n` は `ん` になり、途中の子音は捨てる。
    pub fn flush(self: *Converter, gpa: Allocator, mode: Kana, out: *std.ArrayList(u8)) Allocator.Error!void {
        while (self.len > 0) try self.settle(gpa, mode, out);
    }

    /// 1文字消す。溜めている文字がなければ false。
    pub fn backspace(self: *Converter) bool {
        if (self.len == 0) return false;
        self.len -= 1;
        return true;
    }

    /// 溜めている文字をすべて捨てる。なければ false。
    pub fn clear(self: *Converter) bool {
        defer self.len = 0;
        return self.len > 0;
    }

    fn canExtend(self: *const Converter, c: u21) bool {
        if (c >= 0x80 or self.len == max_input) return false;
        var text = self.buf;
        text[self.len] = @intCast(c);
        const extended = text[0 .. self.len + 1];
        return self.table.rules.contains(extended) or self.table.hasLonger(extended);
    }

    /// 溜めている文字が規則に合えばかなを出し、合わなければ捨てる。
    fn settle(self: *Converter, gpa: Allocator, mode: Kana, out: *std.ArrayList(u8)) Allocator.Error!void {
        const rule = self.table.rules.get(self.pending()) orelse {
            self.len = 0;
            return;
        };
        switch (mode) {
            .hiragana => try out.appendSlice(gpa, rule.hiragana),
            .katakana => if (rule.katakana) |text|
                try out.appendSlice(gpa, text)
            else
                try kana.appendKatakana(gpa, out, rule.hiragana),
        }
        @memcpy(self.buf[0..rule.next.len], rule.next);
        self.len = rule.next.len;
    }
};

// ---- テスト ----

const testing = std.testing;

/// `input` を打った後の、出たかなと残ったローマ字を比べる。
fn expectConvert(table: *const Table, mode: Kana, input: []const u8, output: []const u8, pending: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var converter: Converter = .{ .table = table };
    var it = (try std.unicode.Utf8View.init(input)).iterator();
    while (it.nextCodepoint()) |c| try converter.feed(testing.allocator, c, mode, &out);
    errdefer std.debug.print("入力: {s}\n", .{input});
    try testing.expectEqualStrings(output, out.items);
    try testing.expectEqualStrings(pending, converter.pending());
}

test "ローマ字かな変換" {
    var table: Table = try .init(testing.allocator, .jp, &.{});
    defer table.deinit();
    const cases = [_][3][]const u8{
        .{ "aiueo", "あいうえお", "" },
        .{ "toukyou", "とうきょう", "" },
        .{ "shashinnwo", "しゃしんを", "" },
        .{ "kitte", "きって", "" },
        .{ "ky", "", "ky" },
        // ん
        .{ "n", "", "n" },
        .{ "kanji", "かんじ", "" },
        .{ "nn", "ん", "" },
        .{ "n'a", "んあ", "" },
        .{ "kinyou", "きにょう", "" },
        .{ "n.", "ん。", "" },
        .{ "n1", "ん1", "" },
        // 次に残る文字
        .{ "hh", "っ", "h" },
        .{ "mm", "ん", "m" },
        .{ "samma", "さんま", "" },
        .{ "ttt", "っっ", "t" },
        // 合わなくなった分は捨てる
        .{ "kta", "た", "" },
        .{ "kyk", "", "k" },
        .{ "k1", "1", "" },
        // 記号と、規則にない文字
        .{ "zhzjzkzl", "←↓↑→", "" },
        .{ "z/z.z[z]", "・…『』", "" },
        .{ "[a-],.", "「あー」、。", "" },
        .{ "kあ", "あ", "" },
        .{ "(1)", "(1)", "" },
        .{ "xtuxtsuxya", "っっゃ", "" },
        .{ "vuxka", "う゛か", "" },
    };
    for (cases) |case| try expectConvert(&table, .hiragana, case[0], case[1], case[2]);
    try expectConvert(&table, .katakana, "vaxkaxke-nn.", "ヴァヵヶーン。", "");
}

test "すべての規則が、続けて打つと書いたとおりのかなになる" {
    var table: Table = try .init(testing.allocator, .jp, &.{});
    defer table.deinit();
    for (table.rules.values()) |rule| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        var converter: Converter = .{ .table = &table };
        for (rule.input) |c| try converter.feed(testing.allocator, c, .hiragana, &out);
        if (rule.next.len == 0) try converter.flush(testing.allocator, .hiragana, &out);
        try testing.expectEqualStrings(rule.hiragana, out.items);
        try testing.expectEqualStrings(rule.next, converter.pending());
    }
}

test "句読点の設定" {
    for ([_]struct { Kutouten, []const u8 }{
        .{ .jp, "。、" },
        .{ .en, "．，" },
        .{ .@"jp-en", "。，" },
        .{ .@"en-jp", "．、" },
    }) |case| {
        var table: Table = try .init(testing.allocator, case[0], &.{});
        defer table.deinit();
        try expectConvert(&table, .hiragana, ".,", case[1], "");
    }
}

test "利用者の規則は追加と上書きができる" {
    var table: Table = try .init(testing.allocator, .jp, &.{
        .{ .input = "z.", .output = "・・・" },
        .{ .input = "kax", .output = "かっくす" },
        .{ .input = "0123456789abcdef", .output = "長" },
    });
    defer table.deinit();
    try expectConvert(&table, .hiragana, "z.", "・・・", "");
    // 既定の規則より長い規則を足すと、次の文字まで待つ
    try expectConvert(&table, .hiragana, "ka", "", "ka");
    try expectConvert(&table, .hiragana, "kax", "かっくす", "");
    try expectConvert(&table, .hiragana, "kaki", "かき", "");
    try expectConvert(&table, .hiragana, "0123456789abcdef", "長", "");
}

test "区切り、1字消去、取り消し" {
    var table: Table = try .init(testing.allocator, .jp, &.{});
    defer table.deinit();
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var converter: Converter = .{ .table = &table };

    try testing.expect(!converter.continues('l')); // 単独の l は操作
    try converter.feed(gpa, 'z', .hiragana, &out);
    try testing.expect(converter.continues('l')); // zl は →
    try testing.expect(!converter.continues('q'));
    try converter.flush(gpa, .hiragana, &out);
    try testing.expectEqualStrings("", out.items);

    try converter.feed(gpa, 'n', .katakana, &out);
    try converter.flush(gpa, .katakana, &out);
    try testing.expectEqualStrings("ン", out.items);

    try converter.feed(gpa, 'k', .hiragana, &out);
    try converter.feed(gpa, 'y', .hiragana, &out);
    try testing.expect(converter.backspace());
    try testing.expectEqualStrings("k", converter.pending());
    try testing.expect(converter.clear());
    try testing.expect(!converter.clear());
    try testing.expect(!converter.backspace());
}

test "どんな順に打っても終わり、UTF-8 が壊れない" {
    var table: Table = try .init(testing.allocator, .jp, &.{});
    defer table.deinit();
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var converter: Converter = .{ .table = &table };
    for (0..20_000) |_| {
        const c: u21 = if (random.uintLessThan(u8, 50) == 0) 'あ' else random.intRangeAtMost(u8, ' ', '~');
        try converter.feed(testing.allocator, c, .hiragana, &out);
    }
    try testing.expect(std.unicode.utf8ValidateSlice(out.items));
}

fn initAndDiscard(gpa: Allocator) !void {
    var table: Table = try .init(gpa, .jp, &.{.{ .input = "a", .output = "b" }});
    table.deinit();
}

test "メモリ確保に失敗しても漏れない" {
    try testing.checkAllAllocationFailures(testing.allocator, initAndDiscard, .{});
}
