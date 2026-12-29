//! 個人辞書。確定した候補を覚え、ファイルに保存する。
//!
//! 複数の oretty が同じファイルを使う。前回の保存より後の操作を `journal` に残しておき、
//! 保存のときに最新のファイルを読み直して、その上に操作をやり直す。
//! こうすると、ほかのプロセスの学習も、こちらで消した候補も失われない。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const Writer = std.Io.Writer;
const dict = @import("dict.zig");
const encoding = @import("encoding.zig");
const Section = dict.Section;
const Query = dict.Query;
const Candidate = dict.Candidate;

const max_file_size = 64 * 1024 * 1024;

pub const UserDict = struct {
    gpa: Allocator,
    path: []const u8,
    state: State,
    journal: Journal,

    /// 空で始める。ファイルがあれば続けて `refresh` を呼ぶ。`path` は写す。
    pub fn init(gpa: Allocator, path: []const u8) Allocator.Error!UserDict {
        return .{
            .gpa = gpa,
            .path = try gpa.dupe(u8, path),
            .state = .{ .arena = .init(gpa) },
            .journal = .{ .arena = .init(gpa) },
        };
    }

    /// 保存していない操作は失われる。先に `save` を呼ぶこと。
    pub fn deinit(self: *UserDict) void {
        self.gpa.free(self.path);
        self.state.arena.deinit();
        self.journal.arena.deinit();
        self.* = undefined;
    }

    pub fn search(self: *const UserDict, query: Query, out: *dict.Candidates) Allocator.Error!void {
        const entry = self.state.sections.getPtrConst(query.section).getPtr(query.midashi) orelse return;
        if (query.okuri) |okuri| {
            if (entry.findBlock(okuri)) |block| try addWords(block.words.items, out);
        }
        try addWords(entry.words.items, out);
    }

    fn addWords(words: []const Word, out: *dict.Candidates) Allocator.Error!void {
        for (words) |word| if (!word.isOpaque()) try out.add(word.candidate);
    }

    /// 送りなしの見出しのうち、prefix で始まり、それより長いものを、新しい順に足す。
    pub fn complete(self: *const UserDict, arena: Allocator, prefix: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
        const entries = self.state.sections.getPtrConst(.okuri_nasi);
        const Found = struct { midashi: []const u8, used: i64 };
        var found: std.ArrayList(Found) = .empty;
        for (entries.keys(), entries.values()) |midashi, entry| {
            if (midashi.len <= prefix.len or !std.mem.startsWith(u8, midashi, prefix)) continue;
            if (std.unicode.utf8ValidateSlice(midashi)) try found.append(arena, .{ .midashi = midashi, .used = entry.used });
        }
        std.mem.sortUnstable(Found, found.items, {}, struct {
            fn newerFirst(_: void, a: Found, b: Found) bool {
                return a.used > b.used;
            }
        }.newerFirst);
        for (found.items) |item| try out.append(arena, try arena.dupe(u8, item.midashi));
    }

    /// 候補を先頭に置く。辞書の形で書けない見出しや語は覚えない。
    pub fn learn(self: *UserDict, query: Query, candidate: Candidate) Allocator.Error!void {
        if (!isStorable(query, candidate)) return;
        try self.record(.{ .kind = .learn, .query = query, .candidate = candidate });
    }

    /// 候補を消す。個人辞書になければ何もしない。
    pub fn purge(self: *UserDict, query: Query, candidate: Candidate) Allocator.Error!void {
        try self.record(.{ .kind = .purge, .query = query, .candidate = candidate });
    }

    fn record(self: *UserDict, op: Operation) Allocator.Error!void {
        try self.journal.append(op);
        try self.state.apply(op);
    }

    pub fn hasUnsaved(self: *const UserDict) bool {
        return self.journal.list.items.len > 0;
    }

    /// ファイルの内容に、まだ保存していない操作を重ねる。
    /// ファイルがなければ、今の内容をそのまま使う。失敗したら何も変わらない。
    pub fn refresh(self: *UserDict, io: Io) !void {
        const source = Dir.cwd().readFileAlloc(io, self.path, self.gpa, .limited(max_file_size)) catch |err| switch (err) {
            error.FileNotFound => return,
            else => |e| return e,
        };
        defer self.gpa.free(source);
        const text = try encoding.toUtf8Alloc(self.gpa, source);
        defer self.gpa.free(text);

        var fresh: State = .{ .arena = .init(self.gpa) };
        errdefer fresh.arena.deinit();
        try fresh.load(text);
        for (self.journal.list.items) |op| try fresh.apply(op);
        self.state.arena.deinit();
        self.state = fresh;
    }

    /// 保存していない操作があれば、ファイルを読み直して統合し、置き換える。
    /// 失敗しても元のファイルは残り、操作も覚えているので、後でもう一度呼べばよい。
    /// ほかのプロセスが保存中なら `error.WouldBlock` を返し、待たない。
    pub fn save(self: *UserDict, io: Io) !void {
        if (!self.hasUnsaved()) return;
        const cwd = Dir.cwd();

        // シンボリックリンクなら、リンクを残して先のファイルを置き換える
        const target = cwd.realPathFileAlloc(io, self.path, self.gpa) catch |err| switch (err) {
            error.FileNotFound => try self.gpa.dupeSentinel(u8, self.path, 0),
            else => |e| return e,
        };
        defer self.gpa.free(target);
        if (std.fs.path.dirname(target)) |parent| try cwd.createDirPath(io, parent);

        const lock_path = try std.mem.concat(self.gpa, u8, &.{ target, ".lock" });
        defer self.gpa.free(lock_path);
        const lock = try cwd.createFile(io, lock_path, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true });
        defer lock.close(io);

        try self.refresh(io);

        // 利用者が絞った読み取り権限を、置き換えで緩めない
        const permissions: Io.File.Permissions = if (builtin.os.tag == .windows)
            .default_file
        else if (cwd.statFile(io, target, .{})) |stat| stat.permissions else |err| switch (err) {
            error.FileNotFound => .default_file,
            else => |e| return e,
        };
        var atomic = try cwd.createFileAtomic(io, target, .{ .replace = true, .permissions = permissions });
        defer atomic.deinit(io);
        var buf: [4096]u8 = undefined;
        var writer = atomic.file.writer(io, &buf);
        try self.state.write(self.gpa, &writer.interface);
        try writer.interface.flush();
        try atomic.file.sync(io);
        try atomic.replace(io);

        self.journal.clear();
    }
};

const Operation = struct {
    kind: enum { learn, purge },
    query: Query,
    candidate: Candidate,
};

const Journal = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Operation) = .empty,

    fn append(self: *Journal, op: Operation) Allocator.Error!void {
        const a = self.arena.allocator();
        try self.list.append(a, .{
            .kind = op.kind,
            .query = .{
                .section = op.query.section,
                .midashi = try a.dupe(u8, op.query.midashi),
                .okuri = if (op.query.okuri) |okuri| try a.dupe(u8, okuri) else null,
            },
            .candidate = .{
                .word = try a.dupe(u8, op.candidate.word),
                .annotation = try a.dupe(u8, op.candidate.annotation),
            },
        });
    }

    fn clear(self: *Journal) void {
        self.list = .empty;
        _ = self.arena.reset(.free_all);
    }
};

const Word = struct {
    candidate: Candidate,
    /// 使えない候補（Lisp の式など）の、書かれたままの文字列。候補には出さず、保存のときに書き戻す。
    raw: []const u8 = "",

    fn isOpaque(self: Word) bool {
        return self.raw.len > 0;
    }
};

const Block = struct {
    okuri: []const u8,
    words: std.ArrayList(Word) = .empty,
};

const Entry = struct {
    /// 大きいほど最近使った
    used: i64,
    words: std.ArrayList(Word) = .empty,
    blocks: std.ArrayList(Block) = .empty,

    fn findBlock(self: *const Entry, okuri: []const u8) ?*Block {
        for (self.blocks.items) |*block| if (std.mem.eql(u8, block.okuri, okuri)) return block;
        return null;
    }
};

/// ファイル1つ分の内容。
const State = struct {
    arena: std.heap.ArenaAllocator,
    sections: std.EnumArray(Section, std.array_hash_map.String(Entry)) = .initFill(.empty),
    /// 形がおかしくて読めなかった行。消さずに書き戻す。
    malformed: std.ArrayList([]const u8) = .empty,
    clock: i64 = 0,

    /// 見出しは新しい順に書かれている。
    fn load(self: *State, text: []const u8) Allocator.Error!void {
        const a = self.arena.allocator();
        var order: i64 = 0;
        var lines: dict.LineIterator = .{ .text = text };
        while (lines.next()) |line| switch (line) {
            .malformed => |raw| try self.malformed.append(a, try a.dupe(u8, raw)),
            .entry => |source| {
                order -= 1;
                const entry = try self.getOrCreate(source.section, source.midashi, order);
                var body: dict.BodyIterator = .init(source.section, source.body);
                while (body.next()) |item| {
                    const words = if (item.okuri) |okuri| &(try self.getOrCreateBlock(entry, okuri)).words else &entry.words;
                    if (try dict.parseCandidate(a, item.text)) |candidate| {
                        if (findWord(words.items, candidate.word) == null) try words.append(a, .{ .candidate = candidate });
                    } else {
                        try words.append(a, .{ .candidate = .{ .word = "", .annotation = "" }, .raw = try a.dupe(u8, item.text) });
                    }
                }
            },
        };
    }

    fn apply(self: *State, op: Operation) Allocator.Error!void {
        switch (op.kind) {
            .learn => {
                self.clock += 1;
                const entry = try self.getOrCreate(op.query.section, op.query.midashi, self.clock);
                entry.used = self.clock;
                try self.moveToFront(&entry.words, op.candidate);
                if (op.query.okuri) |okuri| {
                    try self.moveToFront(&(try self.getOrCreateBlock(entry, okuri)).words, op.candidate);
                }
            },
            .purge => {
                const entries = self.sections.getPtr(op.query.section);
                const entry = entries.getPtr(op.query.midashi) orelse return;
                removeWord(&entry.words, op.candidate.word);
                // ほかの送り仮名の中に残すと、消したはずの候補がまた出る
                var i: usize = 0;
                while (i < entry.blocks.items.len) {
                    const block = &entry.blocks.items[i];
                    removeWord(&block.words, op.candidate.word);
                    if (block.words.items.len == 0) _ = entry.blocks.orderedRemove(i) else i += 1;
                }
                if (entry.words.items.len == 0 and entry.blocks.items.len == 0) {
                    _ = entries.swapRemove(op.query.midashi); // 並びは `used` で決まる
                }
            },
        }
    }

    fn getOrCreate(self: *State, section: Section, midashi: []const u8, used: i64) Allocator.Error!*Entry {
        const a = self.arena.allocator();
        const entries = self.sections.getPtr(section);
        if (entries.getPtr(midashi)) |entry| return entry;
        try entries.put(a, try a.dupe(u8, midashi), .{ .used = used });
        return entries.getPtr(midashi).?;
    }

    fn getOrCreateBlock(self: *State, entry: *Entry, okuri: []const u8) Allocator.Error!*Block {
        if (entry.findBlock(okuri)) |block| return block;
        const a = self.arena.allocator();
        try entry.blocks.append(a, .{ .okuri = try a.dupe(u8, okuri) });
        return &entry.blocks.items[entry.blocks.items.len - 1];
    }

    fn moveToFront(self: *State, words: *std.ArrayList(Word), candidate: Candidate) Allocator.Error!void {
        const a = self.arena.allocator();
        var word: Word = undefined;
        if (findWord(words.items, candidate.word)) |i| {
            word = words.orderedRemove(i);
            const known = word.candidate.annotation;
            if (candidate.annotation.len > 0 and !std.mem.eql(u8, known, candidate.annotation)) {
                word.candidate.annotation = try a.dupe(u8, candidate.annotation);
            }
        } else word = .{ .candidate = .{
            .word = try a.dupe(u8, candidate.word),
            .annotation = try a.dupe(u8, candidate.annotation),
        } };
        try words.insert(a, 0, word);
    }

    fn write(self: *const State, gpa: Allocator, writer: *Writer) (Allocator.Error || Writer.Error)!void {
        try writer.writeAll(";; -*- mode: fundamental; coding: utf-8 -*-\n");
        try writer.writeAll(dict.okuri_ari_header ++ "\n");
        try self.writeSection(gpa, writer, .okuri_ari);
        try writer.writeAll(dict.okuri_nasi_header ++ "\n");
        try self.writeSection(gpa, writer, .okuri_nasi);
        for (self.malformed.items) |line| try writer.print("{s}\n", .{line});
    }

    fn writeSection(self: *const State, gpa: Allocator, writer: *Writer, section: Section) (Allocator.Error || Writer.Error)!void {
        const entries = self.sections.getPtrConst(section);
        const order = try gpa.alloc(usize, entries.count());
        defer gpa.free(order);
        for (order, 0..) |*slot, i| slot.* = i;
        std.mem.sortUnstable(usize, order, entries.values(), struct {
            fn newerFirst(values: []const Entry, x: usize, y: usize) bool {
                return values[x].used > values[y].used;
            }
        }.newerFirst);
        for (order) |i| {
            const entry = entries.values()[i];
            try writer.print("{s} /", .{entries.keys()[i]});
            try writeWords(writer, entry.words.items);
            for (entry.blocks.items) |block| {
                try writer.print("[{s}/", .{block.okuri});
                try writeWords(writer, block.words.items);
                try writer.writeAll("]/");
            }
            try writer.writeByte('\n');
        }
    }

    fn writeWords(writer: *Writer, words: []const Word) Writer.Error!void {
        for (words) |word| {
            if (word.isOpaque()) try writer.writeAll(word.raw) else try dict.writeCandidate(writer, word.candidate);
            try writer.writeByte('/');
        }
    }
};

fn findWord(words: []const Word, text: []const u8) ?usize {
    for (words, 0..) |word, i| {
        if (!word.isOpaque() and std.mem.eql(u8, word.candidate.word, text)) return i;
    }
    return null;
}

fn removeWord(words: *std.ArrayList(Word), text: []const u8) void {
    if (findWord(words.items, text)) |i| _ = words.orderedRemove(i);
}

/// 辞書の1行として書き、同じ内容に読み直せるか。
fn isStorable(query: Query, candidate: Candidate) bool {
    if (query.midashi.len == 0 or query.midashi[0] == ';' or candidate.word.len == 0) return false;
    if (std.mem.indexOfScalar(u8, query.midashi, ' ') != null) return false;
    if (query.okuri) |okuri| {
        if (query.section != .okuri_ari or okuri.len == 0) return false;
        if (std.mem.indexOfScalar(u8, okuri, '/') != null) return false;
    }
    for ([_][]const u8{ query.midashi, query.okuri orelse "", candidate.word, candidate.annotation }) |text| {
        if (!std.unicode.utf8ValidateSlice(text)) return false;
        for (text) |c| if (std.ascii.isControl(c)) return false;
    }
    return true;
}

// ---- テスト ----

const testing = std.testing;

const TestFile = struct {
    tmp: testing.TmpDir,
    path_buf: [128]u8 = undefined,
    path_len: usize = 0,

    fn init(self: *TestFile, sub_path: []const u8) !void {
        self.* = .{ .tmp = testing.tmpDir(.{}) };
        const full = try std.fmt.bufPrint(&self.path_buf, ".zig-cache/tmp/{s}/{s}", .{ &self.tmp.sub_path, sub_path });
        self.path_len = full.len;
    }

    fn path(self: *const TestFile) []const u8 {
        return self.path_buf[0..self.path_len];
    }

    fn open(self: *const TestFile) !UserDict {
        var user: UserDict = try .init(testing.allocator, self.path());
        errdefer user.deinit();
        try user.refresh(testing.io);
        return user;
    }

    fn put(self: *const TestFile, content: []const u8) !void {
        try Dir.cwd().writeFile(testing.io, .{ .sub_path = self.path(), .data = content });
    }

    fn expect(self: *const TestFile, body: []const u8) !void {
        const content = try Dir.cwd().readFileAlloc(testing.io, self.path(), testing.allocator, .unlimited);
        defer testing.allocator.free(content);
        const header = ";; -*- mode: fundamental; coding: utf-8 -*-\n";
        try testing.expect(std.mem.startsWith(u8, content, header));
        try testing.expectEqualStrings(body, content[header.len..]);
    }
};

fn nasi(midashi: []const u8) Query {
    return .{ .section = .okuri_nasi, .midashi = midashi };
}

fn ari(midashi: []const u8, okuri: []const u8) Query {
    return .{ .section = .okuri_ari, .midashi = midashi, .okuri = okuri };
}

fn plain(word: []const u8) Candidate {
    return .{ .word = word, .annotation = "" };
}

fn expectSearch(user: *const UserDict, query: Query, expected: []const []const u8) !void {
    var out: dict.Candidates = .init(testing.allocator);
    defer out.deinit();
    try user.search(query, &out);
    try testing.expectEqual(expected.len, out.items().len);
    for (expected, out.items()) |word, candidate| try testing.expectEqualStrings(word, candidate.word);
}

test "見出しの続きを、新しい順に出す" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    try file.put(";; okuri-ari entries.\nかk /書/\n;; okuri-nasi entries.\nかんじ /漢字/\nか /蚊/\nかい /貝/\nき /木/\n");
    var user = try file.open();
    defer user.deinit();
    try user.learn(nasi("かお"), plain("顔"));
    try user.learn(nasi("かい"), plain("貝"));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{
        .{ "か", "かい かお かんじ" },
        .{ "", "かい かお かんじ か き" },
        .{ "かんじ", "" },
    }) |case| {
        var out: std.ArrayList([]const u8) = .empty;
        try user.complete(arena.allocator(), case[0], &out);
        try testing.expectEqualStrings(case[1], try std.mem.join(arena.allocator(), " ", out.items));
    }
}

test "学習した候補が先頭に来て、保存して読み直せる" {
    var file: TestFile = undefined;
    try file.init("new/dir/user.dict"); // フォルダも作る
    defer file.tmp.cleanup();
    {
        var user = try file.open();
        defer user.deinit();
        try testing.expect(!user.hasUnsaved());
        try user.learn(nasi("かんじ"), .{ .word = "漢字", .annotation = "kanji" });
        try user.learn(nasi("かんじ"), plain("感じ"));
        try user.learn(nasi("か"), plain("蚊"));
        try user.learn(nasi("かんじ"), plain("漢字")); // 注釈は残る
        try user.learn(ari("かk", "く"), plain("書"));
        try user.learn(ari("かk", "き"), plain("描"));
        try user.learn(nasi("url"), plain("a/b"));
        try user.save(testing.io);
        try testing.expect(!user.hasUnsaved());
    }
    try file.expect(
        \\;; okuri-ari entries.
        \\かk /描/書/[く/書/]/[き/描/]/
        \\;; okuri-nasi entries.
        \\url /(concat "a\057b")/
        \\かんじ /漢字;kanji/感じ/
        \\か /蚊/
        \\
    );
    var user = try file.open();
    defer user.deinit();
    try expectSearch(&user, nasi("かんじ"), &.{ "漢字", "感じ" });
    try expectSearch(&user, ari("かk", "く"), &.{ "書", "描" });
    try expectSearch(&user, ari("かk", "け"), &.{ "描", "書" });
    try expectSearch(&user, nasi("url"), &.{"a/b"});
    try expectSearch(&user, nasi("ない"), &.{});
}

test "削除" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    try file.put(";; okuri-ari entries.\nかk /書/掛/[く/書/]/[け/掛/書/]/\n;; okuri-nasi entries.\nか /蚊/\n");
    var user = try file.open();
    defer user.deinit();
    try user.purge(ari("かk", "く"), plain("書"));
    try user.purge(nasi("か"), plain("蚊"));
    try user.purge(nasi("か"), plain("ない"));
    try expectSearch(&user, ari("かk", "く"), &.{"掛"});
    try expectSearch(&user, nasi("か"), &.{});
    try user.save(testing.io);
    try file.expect(";; okuri-ari entries.\nかk /掛/[け/掛/]/\n;; okuri-nasi entries.\n");
}

test "2つのプロセスの学習と削除を統合する" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    try file.put("a /1/2/\nb /1/\n");
    var first = try file.open();
    defer first.deinit();
    var second = try file.open();
    defer second.deinit();

    try first.learn(nasi("c"), plain("1"));
    try first.purge(nasi("a"), plain("1"));
    try second.learn(nasi("a"), plain("3"));
    try second.learn(nasi("d"), plain("1"));
    try first.save(testing.io);
    try second.save(testing.io);
    try file.expect(";; okuri-ari entries.\n;; okuri-nasi entries.\nd /1/\na /3/2/\nc /1/\nb /1/\n");
    // 保存した側には、相手の学習も入る
    try expectSearch(&second, nasi("c"), &.{"1"});

    // 前に保存した操作を、もう一度適用しない
    try second.purge(nasi("c"), plain("1"));
    try second.save(testing.io);
    try first.learn(nasi("e"), plain("1"));
    try first.save(testing.io);
    try expectSearch(&first, nasi("c"), &.{});
}

test "読めない部分も消さずに書き戻す" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    try file.put("today /(skk-current-date)/今日/\nbroken line\nb /1/\n");
    var user = try file.open();
    defer user.deinit();
    try expectSearch(&user, nasi("today"), &.{"今日"});
    try user.learn(nasi("b"), plain("2"));
    try user.save(testing.io);
    try file.expect(";; okuri-ari entries.\n;; okuri-nasi entries.\nb /2/1/\ntoday /(skk-current-date)/今日/\nbroken line\n");
}

test "EUC-JP の個人辞書は UTF-8 にして保存する" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    try file.put("\xa4\xa2\xa4\xa4 /\xb0\xa6/\n");
    var user = try file.open();
    defer user.deinit();
    try user.learn(nasi("あい"), plain("藍"));
    try user.save(testing.io);
    try file.expect(";; okuri-ari entries.\n;; okuri-nasi entries.\nあい /藍/愛/\n");
}

test "読めないファイルは上書きせず、操作も失わない" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    const iso2022 = "\x1b$B4A\x1b(B";
    try file.put(iso2022);
    var user: UserDict = try .init(testing.allocator, file.path());
    defer user.deinit();
    try testing.expectError(error.UnsupportedEncoding, user.refresh(testing.io));
    try user.learn(nasi("a"), plain("b"));
    try testing.expectError(error.UnsupportedEncoding, user.save(testing.io));
    const content = try Dir.cwd().readFileAlloc(testing.io, file.path(), testing.allocator, .unlimited);
    defer testing.allocator.free(content);
    try testing.expectEqualStrings(iso2022, content);
    try testing.expect(user.hasUnsaved());
}

test "ほかのプロセスが保存中なら待たずに戻る" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    var user = try file.open();
    defer user.deinit();
    try user.learn(nasi("a"), plain("b"));
    {
        const lock = try file.tmp.dir.createFile(testing.io, "user.dict.lock", .{ .lock = .exclusive });
        defer lock.close(testing.io);
        try testing.expectError(error.WouldBlock, user.save(testing.io));
    }
    try user.save(testing.io);
    try file.expect(";; okuri-ari entries.\n;; okuri-nasi entries.\na /b/\n");
}

test "保存の後でファイルが消えても、覚えている内容を書く" {
    var file: TestFile = undefined;
    try file.init("user.dict");
    defer file.tmp.cleanup();
    try file.put("a /1/\n");
    var user = try file.open();
    defer user.deinit();
    try file.tmp.dir.deleteFile(testing.io, "user.dict");
    try user.learn(nasi("b"), plain("2"));
    try user.save(testing.io);
    try file.expect(";; okuri-ari entries.\n;; okuri-nasi entries.\nb /2/\na /1/\n");
}

test "シンボリックリンクと権限を保つ" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var file: TestFile = undefined;
    try file.init("link.dict");
    defer file.tmp.cleanup();
    const io = testing.io;
    try file.tmp.dir.writeFile(io, .{ .sub_path = "real.dict", .data = "a /1/\n", .flags = .{ .permissions = .fromMode(0o600) } });
    try file.tmp.dir.symLink(io, "real.dict", "link.dict", .{});
    var user = try file.open();
    defer user.deinit();
    try user.learn(nasi("a"), plain("2"));
    try user.save(io);
    try file.expect(";; okuri-ari entries.\n;; okuri-nasi entries.\na /2/1/\n");
    const link = try file.tmp.dir.statFile(io, "link.dict", .{ .follow_symlinks = false });
    try testing.expectEqual(.sym_link, link.kind);
    const real = try file.tmp.dir.statFile(io, "real.dict", .{});
    try testing.expectEqual(0o600, real.permissions.toMode() & 0o777);
}

test "辞書の形で書けないものは覚えない" {
    var user: UserDict = try .init(testing.allocator, "unused");
    defer user.deinit();
    try user.learn(nasi(""), plain("a"));
    try user.learn(nasi(";a"), plain("a"));
    try user.learn(nasi("a b"), plain("a"));
    try user.learn(nasi("a"), plain(""));
    try user.learn(nasi("a"), plain("a\nb"));
    try testing.expect(!user.hasUnsaved());
}

fn learnAndPurge(gpa: Allocator) !void {
    var user: UserDict = try .init(gpa, "unused");
    defer user.deinit();
    try user.learn(ari("かk", "く"), .{ .word = "書", .annotation = "x" });
    try user.learn(ari("かk", "く"), .{ .word = "書", .annotation = "y" });
    try user.purge(ari("かk", "く"), plain("書"));
}

test "メモリ確保に失敗しても漏れない" {
    try testing.checkAllAllocationFailures(testing.allocator, learnAndPurge, .{});
}

test "でたらめな操作の後も、書いて読み直すと同じになる" {
    const words = [_][]const u8{ "漢", "a/b", ";", "[", "]", "[く", "(a b)", "(concat \"x\")", "\"", "\\", "(笑)" };
    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    var user: UserDict = try .init(testing.allocator, "unused");
    defer user.deinit();
    for (0..2000) |_| {
        const query: Query = if (random.boolean()) nasi(words[random.uintLessThan(usize, 2)]) else ari("かk", ([_][]const u8{ "く", "き" })[random.uintLessThan(usize, 2)]);
        const candidate: Candidate = .{
            .word = words[random.uintLessThan(usize, words.len)],
            .annotation = if (random.boolean()) "" else words[random.uintLessThan(usize, words.len)],
        };
        if (random.uintLessThan(u8, 3) == 0) try user.purge(query, candidate) else try user.learn(query, candidate);
    }
    var first: Writer.Allocating = .init(testing.allocator);
    defer first.deinit();
    try user.state.write(testing.allocator, &first.writer);

    var reloaded: State = .{ .arena = .init(testing.allocator) };
    defer reloaded.arena.deinit();
    try reloaded.load(first.written());
    try testing.expectEqual(0, reloaded.malformed.items.len);
    var second: Writer.Allocating = .init(testing.allocator);
    defer second.deinit();
    try reloaded.write(testing.allocator, &second.writer);
    try testing.expectEqualStrings(first.written(), second.written());
}

/// 壊れたファイルに操作を重ねても、書いて読み直すと同じになること。違えば、保存のたびに中身が変わっていく。
fn fuzzOne(_: void, smith: *testing.Smith) !void {
    const gpa = testing.allocator;
    var buf: [1024]u8 = undefined;
    const text = encoding.toUtf8Alloc(gpa, dict.fuzzSource(smith, &buf)) catch |err| switch (err) {
        error.UnsupportedEncoding => return,
        else => |e| return e,
    };
    defer gpa.free(text);
    var user: UserDict = try .init(gpa, "unused");
    defer user.deinit();
    try user.state.load(text);
    for (0..8) |_| {
        if (smith.eos()) break;
        var fields: [4][]const u8 = undefined;
        for (&fields) |*field| field.* = dict.fuzz_parts[smith.index(dict.fuzz_parts.len)];
        const query: Query = if (smith.value(bool)) nasi(fields[0]) else ari(fields[0], fields[1]);
        const candidate: Candidate = .{ .word = fields[2], .annotation = fields[3] };
        if (smith.value(bool)) try user.learn(query, candidate) else try user.purge(query, candidate);
    }

    var first: Writer.Allocating = .init(gpa);
    defer first.deinit();
    try user.state.write(gpa, &first.writer);
    var reloaded: State = .{ .arena = .init(gpa) };
    defer reloaded.arena.deinit();
    try reloaded.load(first.written());
    var second: Writer.Allocating = .init(gpa);
    defer second.deinit();
    try reloaded.write(gpa, &second.writer);
    try testing.expectEqualStrings(first.written(), second.written());
}

test "ファズ" {
    try testing.fuzz({}, fuzzOne, .{});
}
