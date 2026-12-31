//! 導入済みのフォントから、端末の文字に使えるものの名前を並べる。

const std = @import("std");
const Allocator = std.mem.Allocator;
const locate = if (@import("builtin").os.tag == .windows) @import("locate_windows.zig") else @import("locate_linux.zig");
const int = @import("font_file.zig").int;

pub const Names = struct {
    /// 等幅のもの
    monospaced: []const []const u8 = &.{},
    /// 補うのに使えるもの。等幅のものと、日本語、中国語、韓国語の文字があるもの。
    /// 補う字形はセルに合わせて縮め、中央に置くので、等幅でなくてよい
    fallback: []const []const u8 = &.{},
};

const Kind = struct { monospaced: bool, cjk: bool };

/// 名前の順。結果は arena に置く
pub fn list(arena: Allocator, io: std.Io, env: *const std.process.Environ.Map) Allocator.Error!Names {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var mono: std.ArrayList([]const u8) = .empty;
    var fallback: std.ArrayList([]const u8) = .empty;
    var scratch: std.heap.ArenaAllocator = .init(arena);
    defer scratch.deinit();
    for (try locate.all(arena, env)) |font| {
        // 太さ違いは同じ名前で並ぶ。1つだけ調べる
        if ((try seen.getOrPut(arena, font.name)).found_existing) continue;
        _ = scratch.reset(.retain_capacity);
        const kind = kindOf(scratch.allocator(), io, font.path, font.index) orelse continue;
        if (kind.monospaced) try mono.append(arena, font.name);
        if (kind.monospaced or kind.cjk) try fallback.append(arena, font.name);
    }
    for ([_][][]const u8{ mono.items, fallback.items }) |names| std.mem.sort([]const u8, names, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.ascii.lessThanIgnoreCase(a, b);
        }
    }.lessThan);
    return .{ .monospaced = mono.items, .fallback = fallback.items };
}

/// 読めなければ null。
/// 「等幅」の印は、全角のあるフォントでは付いていないことがあるので、字の幅を比べる。
/// 何十 MB もあるファイルが多いので、要る所だけを読む
fn kindOf(arena: Allocator, io: std.Io, path: []const u8, index: u32) ?Kind {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer file.close(io);
    return read(.{ .arena = arena, .io = io, .file = file }, index);
}

const Source = struct {
    arena: Allocator,
    io: std.Io,
    file: std.Io.File,

    fn read(self: Source, offset: u64, len: usize) ?[]const u8 {
        const buf = self.arena.alloc(u8, len) catch return null;
        const n = self.file.readPositionalAll(self.io, buf, offset) catch return null;
        return buf[0..n];
    }

    /// 長い表は先頭だけ
    fn table(self: Source, directory: []const u8, tag: *const [4]u8) ?[]const u8 {
        var at: usize = 0;
        while (at + 16 <= directory.len) : (at += 16) {
            if (!std.mem.eql(u8, directory[at..][0..4], tag)) continue;
            return self.read(int(u32, directory, at + 8).?, @min(int(u32, directory, at + 12).?, 512 * 1024));
        }
        return null;
    }
};

fn read(source: Source, index: u32) ?Kind {
    const start = source.read(0, 12) orelse return null;
    const base: u64 = if (std.mem.startsWith(u8, start, "ttcf"))
        int(u32, source.read(12 + 4 * @as(u64, index), 4) orelse return null, 0) orelse return null
    else
        0;
    const count = int(u16, source.read(base, 12) orelse return null, 4) orelse return null;
    const directory = source.read(base + 12, 16 * @as(usize, count)) orelse return null;
    // 読めない形式は、選ばせない（font_file.metrics と同じ）
    if (source.table(directory, "glyf") == null and source.table(directory, "CFF ") == null) return null;
    const cmap = source.table(directory, "cmap") orelse return null;
    const cjk = for ([_]u16{ 'あ', '一', '가' }) |char| {
        if (glyph(cmap, char) != null) break true;
    } else false;
    const hmtx = source.table(directory, "hmtx") orelse return null;
    const metrics = int(u16, source.table(directory, "hhea") orelse return null, 34) orelse return null;
    if (metrics == 0) return null;
    return .{ .monospaced = sameWidth(cmap, hmtx, metrics) orelse false, .cjk = cjk };
}

fn sameWidth(cmap: []const u8, hmtx: []const u8, metrics: u16) ?bool {
    var width: ?u16 = null;
    for ("iMW.0") |char| {
        const id = glyph(cmap, char) orelse return null;
        // 後ろの字は、最後の幅を使う
        const w = int(u16, hmtx, 4 * @as(usize, @min(id, metrics - 1))) orelse return null;
        if (w == 0 or w != width orelse w) return false;
        width = w;
    }
    return true;
}

/// なければ null
fn glyph(cmap: []const u8, char: u16) ?u16 {
    for (0..int(u16, cmap, 2) orelse return null) |i| {
        const at: usize = int(u32, cmap, 4 + 8 * i + 4) orelse return null;
        const id = switch (int(u16, cmap, at) orelse continue) {
            4 => glyph4(cmap, at, char),
            12 => glyph12(cmap, at, char),
            else => continue,
        } orelse continue;
        if (id != 0) return id;
    }
    return null;
}

fn glyph4(cmap: []const u8, at: usize, char: u16) ?u16 {
    const twice: usize = int(u16, cmap, at + 6) orelse return null; // 区間の数の2倍
    var i: usize = 0;
    while (i < twice) : (i += 2) {
        if ((int(u16, cmap, at + 14 + i) orelse return null) < char) continue;
        const first = int(u16, cmap, at + 16 + twice + i) orelse return null;
        if (char < first) return null;
        const delta = int(u16, cmap, at + 16 + 2 * twice + i) orelse return null;
        const place = at + 16 + 3 * twice + i;
        const offset = int(u16, cmap, place) orelse return null;
        if (offset == 0) return char +% delta;
        const id = int(u16, cmap, place + offset + 2 * @as(usize, char - first)) orelse return null;
        return if (id == 0) 0 else id +% delta;
    }
    return null;
}

fn glyph12(cmap: []const u8, at: usize, char: u16) ?u16 {
    for (0..int(u32, cmap, at + 12) orelse return null) |i| {
        const group = at + 16 + 12 * i;
        if ((int(u32, cmap, group + 4) orelse return null) < char) continue;
        const first = int(u32, cmap, group).?;
        if (char < first) return null;
        return std.math.cast(u16, (int(u32, cmap, group + 8) orelse return null) +| (char - first));
    }
    return null;
}

const testing = std.testing;

test list {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env: std.process.Environ.Map = .init(a);
    const both = try list(a, testing.io, &env);
    const names = both.monospaced;
    if (names.len == 0) return error.SkipZigTest;
    var also: usize = 0;
    for (both.fallback) |name| {
        try testing.expect(locate.find(a, &env, name) != null);
        for (names) |n| {
            if (std.mem.eql(u8, n, name)) also += 1;
        }
        // 文字の足しにならないものは出さない
        for ([_][]const u8{ "Arial", "DejaVu Sans" }) |other| try testing.expect(!std.ascii.eqlIgnoreCase(name, other));
    }
    try testing.expectEqual(names.len, also);
    // 等幅ではない日本語のフォント
    for ([_][]const u8{ "Yu Gothic UI", "Noto Sans JP" }) |japanese| {
        for (try locate.all(a, &env)) |font| {
            if (!std.mem.eql(u8, font.name, japanese)) continue;
            for (both.fallback) |name| {
                if (std.mem.eql(u8, name, japanese)) break;
            } else return error.TestUnexpectedResult;
            for (names) |name| try testing.expect(!std.mem.eql(u8, name, japanese));
        }
    }
    for (names, 0..) |name, i| {
        errdefer std.debug.print("{s}\n", .{name});
        if (i > 0) try testing.expect(!std.mem.eql(u8, names[i - 1], name));
        // 選んだ名前で、必ず見つかること
        try testing.expect(locate.find(a, &env, name) != null);
        for ([_][]const u8{ "Arial", "DejaVu Sans", "Segoe UI" }) |other| try testing.expect(!std.ascii.eqlIgnoreCase(name, other));
    }
}

test "壊れたファイルで落ちない" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env: std.process.Environ.Map = .init(a);
    const found = for (locate.default_families) |name| {
        if (locate.find(a, &env, name)) |f| break f;
    } else return error.SkipZigTest;
    const data = try std.Io.Dir.cwd().readFileAlloc(testing.io, found.path, a, .limited(64 << 20));
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, ".zig-cache/tmp/{s}/f", .{&tmp.sub_path});
    var random: std.Random.DefaultPrng = .init(1);
    const r = random.random();
    const head = data[0..@min(data.len, 4096)];
    for (0..200) |i| {
        const copy = try a.dupe(u8, head);
        for (0..r.uintLessThan(usize, 20)) |_| copy[r.uintLessThan(usize, if (i % 2 == 0) 400 else copy.len)] = r.int(u8);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "f", .data = copy[0..r.uintAtMost(usize, copy.len)] });
        _ = kindOf(a, testing.io, path, r.uintLessThan(u32, 3));
    }
}
