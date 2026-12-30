//! フォントに入っている、字形の名前を読む（`post` 表の版2）。

const std = @import("std");
const Allocator = std.mem.Allocator;
const font_file = @import("font_file.zig");
const int = font_file.int;

pub const Named = struct { char: u21, name: []const u8 };

/// 版2で、番号がこれより小さい名前は、フォントに入っていない決まった一覧を指す
const standard_names = 258;

/// 文字の番号順。名前は data を指す。読めない所は飛ばし、表がなければ空を返す
pub fn read(arena: Allocator, data: []const u8) Allocator.Error![]const Named {
    var out: std.ArrayList(Named) = .empty;
    const post = font_file.tableOf(data, 0, "post") orelse return &.{};
    const groups = font_file.charGroups(font_file.tableOf(data, 0, "cmap") orelse return &.{}) orelse return &.{};
    if ((int(u32, post, 0) orelse return &.{}) != 0x0002_0000) return &.{};
    const glyphs: usize = int(u16, post, 32) orelse return &.{};

    // 名前は、長さ1バイトと中身が並んでいるだけなので、先に区切っておく
    var names: std.ArrayList([]const u8) = .empty;
    var at: usize = 34 + 2 * glyphs;
    while (at < post.len) {
        const end = at + 1 + post[at];
        if (end > post.len) break;
        try names.append(arena, post[at + 1 .. end]);
        at = end;
    }

    var i: usize = 0;
    while (i < groups.len) : (i += 12) {
        const first = int(u32, groups, i).?;
        const last = int(u32, groups, i + 4).?;
        const glyph = int(u32, groups, i + 8).?;
        if (last < first or last > std.math.maxInt(u21)) continue;
        // 壊れた表で止まらないように、字形の数までにする
        for (0..@min(last - first + 1, glyphs -| glyph)) |k| {
            const index = int(u16, post, 34 + 2 * (glyph + k)) orelse break;
            if (index < standard_names or index - standard_names >= names.items.len) continue;
            const name = names.items[index - standard_names];
            if (name.len == 0 or !printable(name)) continue;
            try out.append(arena, .{ .char = @intCast(first + k), .name = name });
        }
    }
    return out.items;
}

fn printable(name: []const u8) bool {
    for (name) |c| if (c <= ' ' or c >= 0x7F) return false;
    return true;
}

const testing = std.testing;

/// 文字 U+F000 から3つが、字形 1 から 3 を指すフォント
fn sample(arena: Allocator) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(arena);
    const cmap = "\x00\x00\x00\x01" ++ "\x00\x03\x00\x0A\x00\x00\x00\x0C" ++
        "\x00\x0C\x00\x00\x00\x00\x00\x1C\x00\x00\x00\x00\x00\x00\x00\x01" ++ "\x00\x00\xF0\x00\x00\x00\xF0\x02\x00\x00\x00\x01";
    // 字形 0 と 2 は決まった名前、1 と 3 は入っている名前
    const post = "\x00\x02\x00\x00" ++ @as([28]u8, @splat(0)) ++ "\x00\x04" ++ "\x00\x00\x01\x02\x00\x05\x01\x03" ++ "\x05md-ab" ++ "\x05fa-cd";
    try w.writer.writeAll("\x00\x01\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00");
    var offset: u32 = 12 + 2 * 16;
    for ([_]struct { *const [4]u8, []const u8 }{ .{ "cmap", cmap }, .{ "post", post } }) |t| {
        try w.writer.writeAll(t[0]);
        try w.writer.writeInt(u32, 0, .big);
        try w.writer.writeInt(u32, offset, .big);
        try w.writer.writeInt(u32, @intCast(t[1].len), .big);
        offset += @intCast(t[1].len);
    }
    try w.writer.writeAll(cmap);
    try w.writer.writeAll(post);
    return w.written();
}

test read {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const names = try read(arena.allocator(), try sample(arena.allocator()));
    try testing.expectEqual(2, names.len);
    try testing.expectEqual(0xF000, names[0].char);
    try testing.expectEqualStrings("md-ab", names[0].name);
    try testing.expectEqual(0xF002, names[1].char);
    try testing.expectEqualStrings("fa-cd", names[1].name);
}

test "壊れたフォントで落ちない" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const good = try sample(arena.allocator());
    for (0..good.len) |len| _ = try read(arena.allocator(), good[0..len]);
    var random: std.Random.DefaultPrng = .init(1);
    for (0..5000) |_| {
        const bad = try arena.allocator().dupe(u8, good);
        for (0..3) |_| bad[random.random().uintLessThan(usize, bad.len)] = random.random().int(u8);
        _ = try read(arena.allocator(), bad);
    }
}
