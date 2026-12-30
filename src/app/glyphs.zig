//! 絵文字とアイコン、または漢字の一覧。打った文字で絞り込み、1文字を選ばせる。描くことと、送ることは知らない。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Composer = @import("composer.zig").Composer;
const Env = @import("../skk/engine.zig").Env;
const dict = @import("../skk/dict.zig");
const four_corner = @import("four_corner.zig");
const glyph_names = @import("../font/glyph_names.zig");

pub const Glyph = struct {
    char: u21,
    /// 空白で区切った名前。絵文字は公式の英語の名前が先で、別名と日本語の読みが続く。アイコンはフォントの中の名前が1つ。
    /// 漢字は四角号碼
    names: []const u8,
};

/// 選べるもの全部。最初に開いたときに作り、終わるまで持つ
pub const Catalog = struct {
    pub const Kind = enum { named, four_corner };

    kind: Kind = .named,
    arena: std.heap.ArenaAllocator,
    /// 絵文字、アイコンの順。絵文字は Unicode の並び、アイコンは文字の番号順。漢字は四角号碼の順
    items: []const Glyph,
    /// 使った順番。大きいほど新しく、0 は使っていない
    used: []u32,
    /// フォントに字形がないか。開く側が書く。あるものより後ろに並べる
    missing: []bool,
    used_count: u32 = 0,

    /// font は、終わるまで残しておくこと
    pub fn init(gpa: Allocator, list: []const u8, dictionary: []const u8, font: []const u8) Allocator.Error!Catalog {
        var self: Catalog = .{ .arena = .init(gpa), .items = &.{}, .used = &.{}, .missing = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        var items: std.ArrayList(Glyph) = .empty;
        try addEmoji(arena, &items, list, dictionary);
        for (try glyph_names.read(arena, font)) |named| try items.append(arena, .{ .char = named.char, .names = named.name });
        try self.set(items.items);
        return self;
    }

    /// data は、終わるまで残しておくこと
    pub fn initFourCorner(gpa: Allocator, data: []const u8) Allocator.Error!Catalog {
        var self: Catalog = .{ .kind = .four_corner, .arena = .init(gpa), .items = &.{}, .used = &.{}, .missing = &.{} };
        errdefer self.arena.deinit();
        const arena = self.arena.allocator();
        const entries = try four_corner.read(arena, data);
        const items = try arena.alloc(Glyph, entries.len);
        for (items, entries) |*item, entry| item.* = .{ .char = entry.char, .names = entry.code };
        try self.set(items);
        return self;
    }

    fn set(self: *Catalog, items: []const Glyph) Allocator.Error!void {
        self.used = try self.arena.allocator().alloc(u32, items.len);
        @memset(self.used, 0);
        self.missing = try self.arena.allocator().alloc(bool, items.len);
        @memset(self.missing, false);
        self.items = items;
    }

    pub fn deinit(self: *Catalog) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn use(self: *Catalog, index: u32) void {
        self.used_count += 1;
        self.used[index] = self.used_count;
    }

    /// list は Unicode の emoji-test.txt。名前の空白は `_` にして、1語として扱う。
    /// 複数の文字をつないだものは、部品が並んで出てしまうので除く
    fn addEmoji(arena: Allocator, items: *std.ArrayList(Glyph), list: []const u8, dictionary: []const u8) Allocator.Error!void {
        const Names = struct { all: std.ArrayList(u8) = .empty, official: usize = 0 };
        var names: std.AutoArrayHashMapUnmanaged(u21, Names) = .empty;
        var lines = std.mem.tokenizeScalar(u8, list, '\n');
        while (lines.next()) |line| {
            // 例: `1F431 ; fully-qualified # 🐱 E0.6 cat face`
            const codes, const rest = std.mem.cutScalar(u8, line, ';') orelse continue;
            if (!std.mem.startsWith(u8, std.mem.trimStart(u8, rest, " "), "fully-qualified ")) continue;
            var it = std.mem.tokenizeScalar(u8, codes, ' ');
            const char = std.fmt.parseInt(u21, it.next() orelse continue, 16) catch continue;
            if (it.next()) |next| if (it.next() != null or !std.mem.eql(u8, next, "FE0F")) continue;
            _, const comment = std.mem.cutScalar(u8, rest, '#') orelse continue;
            it = std.mem.tokenizeScalar(u8, comment, ' ');
            _ = it.next(); // 絵文字
            _ = it.next(); // 版
            const found = try names.getOrPutValue(arena, char, .{});
            if (found.found_existing) continue;
            const text = &found.value_ptr.all;
            while (it.next()) |word| {
                if (text.items.len > 0) try text.append(arena, '_');
                try text.appendSlice(arena, word);
            }
            found.value_ptr.official = text.items.len;
        }
        // 辞書は「読み → 絵文字」なので、逆にまとめる
        var entries: dict.LineIterator = .{ .text = dictionary };
        while (entries.next()) |line| if (line == .entry) {
            const midashi = line.entry.midashi;
            var words = std.mem.tokenizeScalar(u8, line.entry.body, '/');
            while (words.next()) |word| {
                const found = names.getPtr(only(std.mem.sliceTo(word, ';')) orelse continue) orelse continue;
                if (std.mem.eql(u8, midashi, found.all.items[0..found.official])) continue;
                if (found.all.items.len > 0) try found.all.append(arena, ' ');
                try found.all.appendSlice(arena, midashi);
            }
        };
        for (names.keys(), names.values()) |char, text| try items.append(arena, .{ .char = char, .names = text.all.items });
    }

    fn only(text: []const u8) ?u21 {
        const view = std.unicode.Utf8View.init(text) catch return null;
        var it = view.iterator();
        const char = it.nextCodepoint() orelse return null;
        return if (it.nextCodepoint() == null) char else null;
    }
};

/// 一覧に出す数。全部を並べると、描くのに時間がかかる
pub const max_shown = 200;

pub const Picker = struct {
    pub const Match = struct {
        index: u32,
        cost: u32,
        /// 一番よく合った名前。何も打っていなければ、最初の名前
        name: []const u8,
    };

    editor: Composer,
    catalog: *Catalog,
    /// よく合う順。同じなら、最近使ったものが先。字形のないものは最後
    matches: std.ArrayList(Match) = .empty,
    selected: usize = 0,
    /// 選んだ行が見えるところまで送る
    reveal: bool = true,

    /// `env` と `catalog` は Picker より長く残しておくこと
    pub fn init(gpa: Allocator, env: *const Env, catalog: *Catalog) Picker {
        var self: Picker = .{ .editor = .init(gpa, env), .catalog = catalog };
        self.editor.line = .{};
        self.filter();
        return self;
    }

    pub fn deinit(self: *Picker) void {
        self.matches.deinit(self.editor.gpa);
        self.editor.deinit();
        self.* = undefined;
    }

    pub fn shown(self: *const Picker) []const Match {
        return self.matches.items[0..@min(self.matches.items.len, max_shown)];
    }

    /// 選んでいるものの、一覧での番号。1つも合わなければ null
    pub fn chosen(self: *const Picker) ?u32 {
        return if (self.selected < self.shown().len) self.shown()[self.selected].index else null;
    }

    pub fn move(self: *Picker, down: bool) void {
        self.selected = if (down) @min(self.selected + 1, self.shown().len -| 1) else self.selected -| 1;
        self.reveal = true;
    }

    /// 打った文字が変わったら呼ぶ
    pub fn filter(self: *Picker) void {
        const before = self.chosen();
        const query: Query = .init(self.catalog.kind, self.editor.line.?.text.items);
        self.matches.clearRetainingCapacity();
        for (self.catalog.items, 0..) |glyph, i| {
            const cost, const name = query.match(glyph.names) orelse continue;
            // メモリが足りなければ、入った分だけを出す
            self.matches.append(self.editor.gpa, .{ .index = @intCast(i), .cost = cost, .name = name }) catch break;
        }
        std.mem.sortUnstable(Match, self.matches.items, self.catalog, struct {
            fn lessThan(catalog: *const Catalog, a: Match, b: Match) bool {
                const missing = catalog.missing[a.index];
                if (missing != catalog.missing[b.index]) return !missing;
                if (a.cost != b.cost) return a.cost < b.cost;
                const x = catalog.used[a.index];
                const y = catalog.used[b.index];
                return if (x != y) x > y else a.index < b.index;
            }
        }.lessThan);
        // カーソルを動かしただけなら、選んだ行は変えない
        if (before != null and before == self.chosen()) return;
        self.selected = 0;
        self.reveal = true;
    }
};

const max_word = 64;

/// 比べやすい形にした1語。英字は小文字、カタカナはひらがなにそろえる
const Word = struct {
    buf: [max_word]u21 = undefined,
    len: usize = 0,

    fn init(text: []const u8) Word {
        var self: Word = .{};
        const view = std.unicode.Utf8View.init(text) catch return self;
        var it = view.iterator();
        while (it.nextCodepoint()) |c| {
            if (self.len == max_word) break;
            self.buf[self.len] = switch (c) {
                'A'...'Z' => c + ('a' - 'A'),
                'ァ'...'ヶ' => c - ('ァ' - 'ぁ'),
                else => c,
            };
            self.len += 1;
        }
        return self;
    }

    fn chars(self: *const Word) []const u21 {
        return self.buf[0..self.len];
    }
};

const Query = union(enum) {
    /// 空白で区切った語の、すべてに合うもの
    names: Terms,
    /// 番号として読めなければ null で、何にも合わない
    four_corner: ?four_corner.Pattern,

    fn init(kind: Catalog.Kind, text: []const u8) Query {
        return switch (kind) {
            .named => .{ .names = .init(text) },
            .four_corner => .{ .four_corner = .parse(text) },
        };
    }

    fn match(self: *const Query, names: []const u8) ?struct { u32, []const u8 } {
        switch (self.*) {
            .names => |*terms| return terms.match(names),
            .four_corner => |*pattern| return switch ((pattern.* orelse return null).match(names)) {
                .yes => .{ 0, names },
                .maybe => .{ 1, names },
                .no => null,
            },
        }
    }
};

const Terms = struct {
    terms: [8]Word = undefined,
    len: usize = 0,

    fn init(text: []const u8) Terms {
        var self: Terms = .{};
        var it = std.mem.tokenizeScalar(u8, text, ' ');
        while (it.next()) |term| {
            if (self.len == self.terms.len) break;
            self.terms[self.len] = .init(term);
            self.len += 1;
        }
        return self;
    }

    /// 合わなければ null。名前は、最初の語に一番よく合ったもの
    fn match(self: *const Terms, names: []const u8) @typeInfo(@TypeOf(Query.match)).@"fn".return_type.? {
        var total: u32 = 0;
        var name: []const u8 = std.mem.sliceTo(names, ' ');
        for (self.terms[0..self.len], 0..) |*term, i| {
            var best: ?u32 = null;
            var it = std.mem.tokenizeScalar(u8, names, ' ');
            while (it.next()) |text| {
                const word: Word = .init(text);
                const c = costOf(word.chars(), term.chars()) orelse continue;
                if (best != null and best.? <= c) continue;
                best = c;
                if (i == 0) name = text;
            }
            total += best orelse return null;
        }
        return .{ total, name };
    }
};

/// 合い方の悪さ。term の文字が順番どおりに含まれていなければ null。
/// 続けて含むもの、区切りの所で合うもの、短いものほど小さい
fn costOf(word: []const u21, term: []const u21) ?u32 {
    if (term.len == 0) return 0;
    if (term.len > word.len) return null;
    const extra: u32 = @intCast(word.len - term.len); // max_word より小さい
    var best: ?u32 = null;
    var from: usize = 0;
    while (std.mem.indexOfPos(u21, word, from, term)) |at| : (from = at + 1) {
        const end = at + term.len;
        const left: u32 = if (at == 0 or isBreak(word[at - 1])) 0 else 200;
        const right: u32 = if (end == word.len or isBreak(word[end])) 0 else 100;
        best = @min(best orelse std.math.maxInt(u32), left + right + extra);
    }
    if (best) |c| return c;

    // 前から順に探して終わりを決め、そこから戻って、なるべく狭い範囲にする
    var matched: usize = 0;
    const end = for (word, 1..) |c, i| {
        if (c == term[matched]) matched += 1;
        if (matched == term.len) break i;
    } else return null;
    var start = end;
    while (matched > 0) {
        start -= 1;
        if (word[start] == term[matched - 1]) matched -= 1;
    }
    const gaps: u32 = @intCast(end - start - term.len);
    const left: u32 = if (start == 0 or isBreak(word[start - 1])) 0 else 200;
    return 1000 + 20 * gaps + left + extra;
}

fn isBreak(c: u21) bool {
    return switch (c) {
        '0'...'9', 'a'...'z' => false,
        '“', '”' => true,
        else => c < 0x80,
    };
}

const testing = std.testing;

fn testCost(word: []const u8, term: []const u8) ?u32 {
    const a: Word = .init(word);
    const b: Word = .init(term);
    return costOf(a.chars(), b.chars());
}

test "四角号碼で絞り込む" {
    var catalog: Catalog = try .initFourCorner(testing.allocator, "U+96E3\tkFourCornerCode\t4051.4\nU+4E00\tkFourCornerCode\t1000.0\nU+4E01\tkFourCornerCode\t4050\n");
    defer catalog.deinit();
    var skk: @import("skk.zig").Skk = undefined;
    try skk.init(testing.allocator, &.{}, null);
    defer skk.deinit();
    var p: Picker = .init(testing.allocator, &skk.env, &catalog);
    defer p.deinit();
    try testing.expectEqual(3, p.shown().len);
    _ = p.editor.insert("*05*.4");
    p.filter();
    // 附角の分からないものは後ろ
    try testing.expectEqual(2, p.shown().len);
    try testing.expectEqual('難', catalog.items[p.chosen().?].char);
    // 字形のないものは、さらに後ろ
    catalog.missing[p.chosen().?] = true;
    p.filter();
    try testing.expectEqual(0x4E01, catalog.items[p.chosen().?].char);
    _ = p.editor.insert("x");
    p.filter();
    try testing.expectEqual(null, p.chosen());
}

test costOf {
    // 左ほどよく合う
    const order = [_][]const u8{ "cat", "md-cat", "md-cat_box", "category", "scat", "concatenate", "c-at", "c-xxx-a-t" };
    for (order[0 .. order.len - 1], order[1..]) |a, b| {
        errdefer std.debug.print("{s} {s}\n", .{ a, b });
        try testing.expect(testCost(a, "cat").? < testCost(b, "cat").?);
    }
    try testing.expectEqual(null, testCost("act", "cat"));
    try testing.expectEqual(null, testCost("ca", "cat"));
    // 前の a ではなく、近いほうの a から数える
    try testing.expectEqual(1000 + 20 + 200 + 4, testCost("acxaxb", "ab").?);
    try testing.expect(testCost("md-github", "gthb") != null);
    try testing.expectEqual(0, testCost("ねこ", "ネコ").?);
    try testing.expectEqual(0, testCost("CAT", "cat").?);
}

test Picker {
    const list =
        \\# group: Animals & Nature
        \\1F431                                      ; fully-qualified     # 🐱 E0.6 cat face
        \\1F408                                      ; fully-qualified     # 🐈 E0.7 cat
        \\1F408 200D 2B1B                            ; fully-qualified     # 🐈‍⬛ E13.0 black cat
        \\2764 FE0F                                  ; fully-qualified     # ❤️ E0.6 red heart
        \\2764                                       ; unqualified         # ❤ E0.6 red heart
        \\1F3FB                                      ; component           # 🏻 E1.0 light skin tone
        \\こわれた行 ; fully-qualified
        \\
    ;
    const dictionary =
        \\;; okuri-nasi entries.
        \\cat /🐱;U+1f431/🐈‍⬛;U+1f408,U+200d,U+2b1b/🐈;U+1f408/
        \\face /🐱;U+1f431/
        \\catch /🎣;U+1f3a3/
        \\ねこ /🐱;U+1f431/🐈;U+1f408/
        \\
    ;
    var catalog: Catalog = try .init(testing.allocator, list, dictionary, "");
    defer catalog.deinit();
    // つないだものと、一覧にないものは除く
    try testing.expectEqual(3, catalog.items.len);
    try testing.expectEqual('🐱', catalog.items[0].char);
    try testing.expectEqual('❤', catalog.items[2].char);
    try testing.expectEqualStrings("cat_face cat face ねこ", catalog.items[0].names);
    try testing.expectEqualStrings("cat ねこ", catalog.items[1].names);

    var skk: @import("skk.zig").Skk = undefined;
    try skk.init(testing.allocator, &.{}, null);
    defer skk.deinit();
    var p: Picker = .init(testing.allocator, &skk.env, &catalog);
    defer p.deinit();
    try testing.expectEqual(0, p.chosen());

    const type_text = struct {
        fn f(picker: *Picker, text: []const u8) void {
            _ = picker.editor.line.?.perform(.@"line_edit.kill_to_start");
            _ = picker.editor.insert(text);
            picker.filter();
        }
    }.f;
    type_text(&p, "cat");
    try testing.expectEqual(2, p.shown().len);
    try testing.expectEqual(0, p.chosen());
    // 使ったものが先になる
    catalog.use(1);
    type_text(&p, "ネコ");
    try testing.expectEqual(1, p.chosen());
    try testing.expectEqualStrings("ねこ", p.shown()[0].name);
    p.move(true);
    p.move(true);
    p.filter();
    try testing.expectEqual(0, p.chosen());
    type_text(&p, "ねこ fc");
    try testing.expectEqual(1, p.shown().len);
    type_text(&p, "犬");
    try testing.expectEqual(null, p.chosen());
    p.move(true);
    try testing.expectEqual(null, p.chosen());
}
