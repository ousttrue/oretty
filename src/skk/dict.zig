//! SKK 辞書の読み込みと検索。
//!
//! 辞書は1行に1見出しのテキスト。
//!
//!     ;; okuri-ari entries.
//!     かk /書;注釈/掛/[く/書/]/
//!     ;; okuri-nasi entries.
//!     かんじ /漢字/感じ/
//!
//! 読み込み時は見出しの位置だけを調べ、候補は検索のときに切り出す。

const std = @import("std");
const Allocator = std.mem.Allocator;
const encoding = @import("encoding.zig");

pub const Error = encoding.Error || error{TooLarge};

const max_file_size = 256 * 1024 * 1024;

pub const Section = enum { okuri_ari, okuri_nasi };

pub const Query = struct {
    section: Section,
    /// 送りありなら、送り仮名の子音まで含む（`かk`）
    midashi: []const u8,
    /// 送り仮名のかな（`く`）。`[く/書/]` の候補を先に出すために使う
    okuri: ?[]const u8 = null,
};

pub const Candidate = struct {
    word: []const u8,
    /// なければ空
    annotation: []const u8,
};

/// 複数の辞書から集めた候補。同じ語は最初の1つだけ残す。
/// 文字列は自分で持つので、辞書を変えたり閉じたりしても使える。
pub const Candidates = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Candidate) = .empty,

    pub fn init(gpa: Allocator) Candidates {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(self: *Candidates) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn items(self: *const Candidates) []const Candidate {
        return self.list.items;
    }

    /// 辞書の1行のうち、見出しを除いた `/候補/候補/` の部分を足す。
    pub fn addBody(self: *Candidates, body: []const u8, query: Query) Allocator.Error!void {
        if (query.section == .okuri_ari) {
            if (query.okuri) |okuri| try self.addMatching(body, query.section, okuri);
        }
        try self.addMatching(body, query.section, null);
    }

    /// `okuri` があれば `[okuri/.../]` の中だけ、なければブロックの外だけを足す。
    fn addMatching(self: *Candidates, body: []const u8, section: Section, okuri: ?[]const u8) Allocator.Error!void {
        var it: BodyIterator = .init(section, body);
        while (it.next()) |item| {
            const wanted = if (okuri) |o| item.okuri != null and std.mem.eql(u8, item.okuri.?, o) else item.okuri == null;
            if (!wanted) continue;
            if (try parseCandidate(self.arena.allocator(), item.text)) |c| try self.append(c);
        }
    }

    /// 同じ語がなければ足す。文字列は写す。
    pub fn add(self: *Candidates, candidate: Candidate) Allocator.Error!void {
        const a = self.arena.allocator();
        try self.append(.{
            .word = try a.dupe(u8, candidate.word),
            .annotation = try a.dupe(u8, candidate.annotation),
        });
    }

    fn append(self: *Candidates, candidate: Candidate) Allocator.Error!void {
        for (self.list.items) |existing| if (std.mem.eql(u8, existing.word, candidate.word)) return;
        try self.list.append(self.arena.allocator(), candidate);
    }
};

/// 辞書の1行から見出しを除いた `/候補/[く/候補/]/` を、候補ごとに分ける。
pub const BodyIterator = struct {
    section: Section,
    tokens: std.mem.TokenIterator(u8, .scalar),
    okuri: ?[]const u8 = null,

    pub const Item = struct {
        /// `[く/.../]` の中なら `く`
        okuri: ?[]const u8,
        /// 書かれたままの `語;注釈`
        text: []const u8,
    };

    pub fn init(section: Section, body: []const u8) BodyIterator {
        return .{ .section = section, .tokens = std.mem.tokenizeScalar(u8, body, '/') };
    }

    pub fn next(self: *BodyIterator) ?Item {
        while (self.tokens.next()) |text| {
            if (self.section == .okuri_ari) {
                if (self.okuri != null and std.mem.eql(u8, text, "]")) {
                    self.okuri = null;
                    continue;
                }
                if (self.okuri == null and text.len > 1 and text[0] == '[') {
                    self.okuri = text[1..];
                    continue;
                }
            }
            return .{ .okuri = self.okuri, .text = text };
        }
        return null;
    }
};

/// UTF-8 の辞書を行ごとに読む。コメントと空行は飛ばす。
pub const LineIterator = struct {
    text: []const u8,
    pos: usize = 0,
    /// 見出し行のない辞書は送りなしとみなす
    section: Section = .okuri_nasi,

    pub const Line = union(enum) {
        entry: struct {
            section: Section,
            /// `text` の中での行の始まり
            start: usize,
            midashi: []const u8,
            body: []const u8,
        },
        /// 形がおかしい行
        malformed: []const u8,
    };

    pub fn next(self: *LineIterator) ?Line {
        while (self.pos < self.text.len) {
            const start = self.pos;
            const end = std.mem.indexOfScalarPos(u8, self.text, start, '\n') orelse self.text.len;
            self.pos = end + 1;
            const line = std.mem.trimEnd(u8, self.text[start..end], "\r");
            if (line.len == 0) continue;
            if (line[0] == ';') {
                if (std.mem.startsWith(u8, line, okuri_ari_header)) self.section = .okuri_ari;
                if (std.mem.startsWith(u8, line, okuri_nasi_header)) self.section = .okuri_nasi;
                continue;
            }
            const space = std.mem.indexOfScalar(u8, line, ' ') orelse 0;
            if (space == 0 or space + 1 >= line.len or line[space + 1] != '/') return .{ .malformed = line };
            return .{ .entry = .{
                .section = self.section,
                .start = start,
                .midashi = line[0..space],
                .body = line[space + 1 ..],
            } };
        }
        return null;
    }
};

pub const okuri_ari_header = ";; okuri-ari entries.";
pub const okuri_nasi_header = ";; okuri-nasi entries.";

pub const Dict = struct {
    /// UTF-8 に直したファイル全体
    text: []const u8,
    okuri_ari: []const Entry,
    okuri_nasi: []const Entry,
    /// 形がおかしくて読み飛ばした行の数
    skipped: u32,

    /// `text` の中の位置。見出しの順に並べ、同じ見出しはファイルに出た順に並べる。
    const Entry = struct {
        start: u32,
        midashi_len: u32,
        body_len: u32,

        fn midashi(self: Entry, text: []const u8) []const u8 {
            return text[self.start..][0..self.midashi_len];
        }

        fn body(self: Entry, text: []const u8) []const u8 {
            return text[self.start + self.midashi_len + 1 ..][0..self.body_len];
        }

        fn lessThan(text: []const u8, a: Entry, b: Entry) bool {
            return switch (std.mem.order(u8, a.midashi(text), b.midashi(text))) {
                .lt => true,
                .gt => false,
                .eq => a.start < b.start,
            };
        }
    };

    /// 結果は `source` を参照しない。
    pub fn parse(gpa: Allocator, source: []const u8) Error!Dict {
        // UTF-8 にすると最大で3倍になる（壊れた1バイトが U+FFFD の3バイトになるとき）。u32 に収まる
        if (source.len > max_file_size) return error.TooLarge;
        const text = try encoding.toUtf8Alloc(gpa, source);
        errdefer gpa.free(text);

        var lists: std.EnumArray(Section, std.ArrayList(Entry)) = .initFill(.empty);
        defer for (&lists.values) |*list| list.deinit(gpa);
        var skipped: u32 = 0;
        var lines: LineIterator = .{ .text = text };
        while (lines.next()) |line| switch (line) {
            .malformed => skipped += 1,
            .entry => |entry| try lists.getPtr(entry.section).append(gpa, .{
                .start = @intCast(entry.start),
                .midashi_len = @intCast(entry.midashi.len),
                .body_len = @intCast(entry.body.len),
            }),
        };

        for (&lists.values) |*list| std.mem.sortUnstable(Entry, list.items, @as([]const u8, text), Entry.lessThan);
        const okuri_ari = try lists.getPtr(.okuri_ari).toOwnedSlice(gpa);
        errdefer gpa.free(okuri_ari);
        return .{
            .text = text,
            .okuri_ari = okuri_ari,
            .okuri_nasi = try lists.getPtr(.okuri_nasi).toOwnedSlice(gpa),
            .skipped = skipped,
        };
    }

    pub fn loadFile(
        gpa: Allocator,
        io: std.Io,
        path: []const u8,
    ) (Error || std.Io.Dir.ReadFileAllocError)!Dict {
        const source = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_file_size));
        defer gpa.free(source);
        return parse(gpa, source);
    }

    pub fn deinit(self: *Dict, gpa: Allocator) void {
        gpa.free(self.text);
        gpa.free(self.okuri_ari);
        gpa.free(self.okuri_nasi);
        self.* = undefined;
    }

    /// 見つかった候補を `out` の後ろに足す。
    pub fn search(self: *const Dict, query: Query, out: *Candidates) Allocator.Error!void {
        const entries = switch (query.section) {
            .okuri_ari => self.okuri_ari,
            .okuri_nasi => self.okuri_nasi,
        };
        var low: usize = 0;
        var high = entries.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            if (std.mem.order(u8, entries[mid].midashi(self.text), query.midashi) == .lt) low = mid + 1 else high = mid;
        }
        for (entries[low..]) |entry| {
            if (!std.mem.eql(u8, entry.midashi(self.text), query.midashi)) return;
            try out.addBody(entry.body(self.text), query);
        }
    }
};

/// `語;注釈` を読む。使えない候補は null。
pub fn parseCandidate(arena: Allocator, text: []const u8) Allocator.Error!?Candidate {
    const split = std.mem.indexOfScalar(u8, text, ';') orelse text.len;
    const word = try unescape(arena, text[0..split]) orelse return null;
    if (word.len == 0) return null;
    const annotation = if (split < text.len) try unescape(arena, text[split + 1 ..]) orelse "" else "";
    return .{ .word = word, .annotation = annotation };
}

/// `parseCandidate` で読み直せる形で書く。
pub fn writeCandidate(writer: *std.Io.Writer, candidate: Candidate) std.Io.Writer.Error!void {
    try writeEscaped(writer, candidate.word);
    if (candidate.annotation.len == 0) return;
    try writer.writeByte(';');
    try writeEscaped(writer, candidate.annotation);
}

fn writeEscaped(writer: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    // `[` と `]` は送り仮名のブロックと、`(` は Lisp の式と紛れることがある
    const plain = std.mem.indexOfAny(u8, text, "/;") == null and
        std.mem.indexOfScalar(u8, "[](", text[0]) == null;
    if (plain) return writer.writeAll(text);
    try writer.writeAll("(concat \"");
    for (text) |c| switch (c) {
        '/', ';' => try writer.print("\\{o:0>3}", .{c}),
        '"', '\\' => try writer.writeAll(&.{ '\\', c }),
        else => try writer.writeByte(c),
    };
    try writer.writeAll("\")");
}

/// 候補や注釈を、表示と送信に使える文字列にする。使えないものは null。
///
/// 辞書では `/` や `;` を `(concat "a\057b")` と書く。ほかの Lisp の式は評価しない。
/// 制御文字を含むものも捨てる。確定するとシェルへ送られ、改行なら実行されてしまうため。
fn unescape(arena: Allocator, text: []const u8) Allocator.Error!?[]const u8 {
    const result = if (std.mem.startsWith(u8, text, "(concat "))
        try evalConcat(arena, text) orelse return null
    else if (isLispCall(text))
        return null
    else
        try arena.dupe(u8, text);
    if (!std.unicode.utf8ValidateSlice(result)) return null;
    for (result) |c| if (std.ascii.isControl(c)) return null;
    return result;
}

/// `(関数名 引数...)` か `(関数-名)` の形か。`(c)` や `(笑)` は普通の候補として残す。
fn isLispCall(text: []const u8) bool {
    if (text.len < 3 or text[0] != '(' or text[text.len - 1] != ')') return false;
    const name_end = std.mem.indexOfScalar(u8, text, ' ') orelse text.len - 1;
    const name = text[1..name_end];
    for (name) |c| if (!std.ascii.isLower(c) and c != '-') return false;
    return name.len > 0 and (name_end < text.len - 1 or std.mem.indexOfScalar(u8, name, '-') != null);
}

/// 文字列だけを並べた concat を評価する。それ以外の形なら null。
fn evalConcat(arena: Allocator, text: []const u8) Allocator.Error!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = "(concat ".len;
    while (i < text.len) {
        switch (text[i]) {
            ' ' => i += 1,
            ')' => return if (i + 1 == text.len) out.items else null,
            '"' => {
                i += 1;
                while (true) {
                    if (i >= text.len) return null;
                    const c = text[i];
                    i += 1;
                    if (c == '"') break;
                    if (c != '\\') {
                        try out.append(arena, c);
                        continue;
                    }
                    // \057 のような8進数か、次の1字そのもの
                    var n: usize = 0;
                    while (n < 3 and i + n < text.len and text[i + n] >= '0' and text[i + n] <= '7') n += 1;
                    if (n > 0) {
                        const byte = std.fmt.parseInt(u8, text[i..][0..n], 8) catch return null;
                        try out.append(arena, byte);
                        i += n;
                    } else {
                        if (i >= text.len) return null;
                        if (text[i] != '"' and text[i] != '\\') return null;
                        try out.append(arena, text[i]);
                        i += 1;
                    }
                }
            },
            else => return null,
        }
    }
    return null;
}

// ---- テスト ----

const testing = std.testing;

const sample =
    \\;; -*- coding: utf-8 -*-
    \\;; okuri-ari entries.
    \\かk /書;文字を/掛/欠/[く/描/書/]/[き/描/]/
    \\;; okuri-nasi entries.
    \\かんじ /漢字/感じ;feeling/幹事/
    \\あい /愛/
    \\かん /缶/
    \\かんじ /監事/漢字/
    \\
;

/// `語;注釈` を空白でつないだものと比べる。
fn expectSearch(dict: *const Dict, query: Query, expected: []const u8) !void {
    var candidates: Candidates = .init(testing.allocator);
    defer candidates.deinit();
    try dict.search(query, &candidates);
    try expectCandidates(&candidates, expected);
}

fn expectCandidates(candidates: *const Candidates, expected: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    for (candidates.items(), 0..) |c, i| {
        if (i > 0) try out.append(testing.allocator, ' ');
        try out.appendSlice(testing.allocator, c.word);
        if (c.annotation.len > 0) try out.print(testing.allocator, ";{s}", .{c.annotation});
    }
    try testing.expectEqualStrings(expected, out.items);
}

test "検索" {
    var dict: Dict = try .parse(testing.allocator, sample);
    defer dict.deinit(testing.allocator);
    try testing.expectEqual(0, dict.skipped);
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "あい" }, "愛");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "かん" }, "缶");
    // 同じ見出しが2行あれば、出た順につなげて重複を除く
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "かんじ" }, "漢字 感じ;feeling 幹事 監事");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "か" }, "");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "んん" }, "");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "かk" }, "");
}

test "送り仮名が合う候補を先に出す" {
    var dict: Dict = try .parse(testing.allocator, sample);
    defer dict.deinit(testing.allocator);
    try expectSearch(&dict, .{ .section = .okuri_ari, .midashi = "かk" }, "書;文字を 掛 欠");
    try expectSearch(&dict, .{ .section = .okuri_ari, .midashi = "かk", .okuri = "く" }, "描 書 掛 欠");
    try expectSearch(&dict, .{ .section = .okuri_ari, .midashi = "かk", .okuri = "け" }, "書;文字を 掛 欠");
}

test "複数の辞書の候補を重複なしでまとめる" {
    var first: Dict = try .parse(testing.allocator, "かんじ /幹事/漢字/");
    defer first.deinit(testing.allocator);
    var second: Dict = try .parse(testing.allocator, sample);
    defer second.deinit(testing.allocator);
    var candidates: Candidates = .init(testing.allocator);
    defer candidates.deinit();
    const query: Query = .{ .section = .okuri_nasi, .midashi = "かんじ" };
    try first.search(query, &candidates);
    try second.search(query, &candidates);
    try expectCandidates(&candidates, "幹事 漢字 感じ;feeling 監事");
}

test "Lisp の式と制御文字" {
    var dict: Dict = try .parse(testing.allocator,
        \\a /(concat "and\057or");(concat "x\073y")/(concat "a" "\"b\\")/[]/(c)/(笑)/
        \\b /(skk-version)/(current-time-string)/(make-string 3 ?a)/(concat "a\012")/(concat "a/(concat (x))/ok/
        \\c /(concat "\343\201\202")/(concat "\377")/(concat "\777")/
    );
    defer dict.deinit(testing.allocator);
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "a" }, "and/or;x;y a\"b\\ [] (c) (笑)");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "b" }, "ok");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "c" }, "あ");

    var raw: Dict = try .parse(testing.allocator, "a /x\ty/z/");
    defer raw.deinit(testing.allocator);
    try expectSearch(&raw, .{ .section = .okuri_nasi, .midashi = "a" }, "z");
}

test "形のおかしい行は読み飛ばす" {
    var dict: Dict = try .parse(testing.allocator, "a\n b /x/\nc x\nd /y/\r\n\r\ne \nf /");
    defer dict.deinit(testing.allocator);
    try testing.expectEqual(4, dict.skipped);
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "d" }, "y");
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "f" }, "");
}

test "EUC-JP の辞書" {
    var dict: Dict = try .parse(testing.allocator, "\xa4\xa2\xa4\xa4 /\xb0\xa6/\n");
    defer dict.deinit(testing.allocator);
    try expectSearch(&dict, .{ .section = .okuri_nasi, .midashi = "あい" }, "愛");
}

test "候補を書いて読み直すと同じになる" {
    for ([_]Candidate{
        .{ .word = "漢字", .annotation = "" },
        .{ .word = "and/or", .annotation = "a;b/c" },
        .{ .word = "[", .annotation = "]" },
        .{ .word = "]", .annotation = "" },
        .{ .word = "[く", .annotation = "" },
        .{ .word = "(foo bar)", .annotation = "(concat \"x\")" },
        .{ .word = "\"\\/057", .annotation = "" },
    }) |candidate| {
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try writeCandidate(&out.writer, candidate);
        var it: BodyIterator = .init(.okuri_ari, out.written());
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        try testing.expectEqualDeep(@as(?Candidate, candidate), try parseCandidate(arena.allocator(), it.next().?.text));
        try testing.expectEqual(null, it.next());
    }
}

fn parseAndSearch(gpa: Allocator, source: []const u8) !void {
    var dict: Dict = try .parse(gpa, source);
    defer dict.deinit(gpa);
    var candidates: Candidates = .init(gpa);
    defer candidates.deinit();
    try dict.search(.{ .section = .okuri_ari, .midashi = "かk", .okuri = "く" }, &candidates);
    try dict.search(.{ .section = .okuri_nasi, .midashi = "かんじ" }, &candidates);
}

test "メモリ確保に失敗しても漏れない" {
    try testing.checkAllAllocationFailures(testing.allocator, parseAndSearch, .{sample});
}

test "途中で切れた辞書や壊れた辞書でも落ちない" {
    // 途中で切れた文字は EUC-JP として読み直される
    for (0..sample.len) |len| try parseAndSearch(testing.allocator, sample[0..len]);
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    const special = "/;[]() \n\r\"\\0k";
    for (0..3000) |_| {
        var buf: [sample.len]u8 = sample.*;
        for (0..random.intRangeAtMost(usize, 1, 6)) |_| {
            buf[random.uintLessThan(usize, buf.len)] = special[random.uintLessThan(usize, special.len)];
        }
        try parseAndSearch(testing.allocator, &buf);
    }
}

/// 組み合わせると、任意のバイト列より奥まで届く
pub const fuzz_parts = [_][]const u8{
    okuri_ari_header ++ "\n", okuri_nasi_header ++ "\n",
    "かk /",
    "かんじ /",
    "a /",
    "書",
    "漢字",
    "\n",                     "\r",
    "/",                      ";",
    "[",                      "]",
    "[く/",
    "]/",                     " ",
    "(",                      ")",
    "\"",                     "\\",
    "(concat \"",             "\\057",
    "\\012",                  "\\377",
    "\")",                    "(x-y)",
    "\u{FEFF}",               "\t",
    "\x00",                   "\x1b",
    "\xa4",                   "\x8f",
};

/// `buf` に収まるだけ部品を並べる。
pub fn fuzzSource(smith: *testing.Smith, buf: []u8) []const u8 {
    var out: std.ArrayList(u8) = .initBuffer(buf);
    while (!smith.eos()) {
        out.appendSliceBounded(fuzz_parts[smith.index(fuzz_parts.len)]) catch break;
    }
    return out.items;
}

fn fuzzOne(_: void, smith: *testing.Smith) !void {
    var buf: [1024]u8 = undefined;
    var dict = Dict.parse(testing.allocator, fuzzSource(smith, &buf)) catch |err| switch (err) {
        error.UnsupportedEncoding => return,
        else => |e| return e,
    };
    defer dict.deinit(testing.allocator);
    var candidates: Candidates = .init(testing.allocator);
    defer candidates.deinit();
    try dict.search(.{ .section = .okuri_ari, .midashi = "かk", .okuri = "く" }, &candidates);
    try dict.search(.{ .section = .okuri_nasi, .midashi = "かんじ" }, &candidates);
    try dict.search(.{ .section = .okuri_nasi, .midashi = "a" }, &candidates);
    for (candidates.items(), 0..) |c, i| {
        // 確定するとシェルへ送られるので、制御文字を通さない
        try testing.expect(c.word.len > 0);
        for ([_][]const u8{ c.word, c.annotation }) |text| {
            try testing.expect(std.unicode.utf8ValidateSlice(text));
            for (text) |b| try testing.expect(!std.ascii.isControl(b));
        }
        for (candidates.items()[0..i]) |other| try testing.expect(!std.mem.eql(u8, c.word, other.word));
    }
}

test "ファズ" {
    try testing.fuzz({}, fuzzOne, .{});
}
