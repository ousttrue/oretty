//! フォントファイルから、大きさを決めるのに必要な値だけを読む。

const std = @import("std");

pub const Metrics = struct {
    /// em に対する、行の高さ（アセントとディセントの合計）の割合
    height_per_em: f32,
};

/// 読めない形式なら null。TrueType の輪郭を持つものだけを受け付ける
/// （ImGui の読み取り部は CFF2 を扱えない。可変フォントは variable.zig が作り替える）
pub fn metrics(data: []const u8, index: u32) ?Metrics {
    const base = start(data, index) orelse return null;
    const count = int(u16, data, base + 4) orelse return null;
    const head = table(data, base, count, "head") orelse return null;
    const hhea = table(data, base, count, "hhea") orelse return null;
    if (table(data, base, count, "glyf") == null and table(data, base, count, "CFF ") == null) return null;
    if (table(data, base, count, "cmap") == null) return null;
    const em = int(u16, head, 18) orelse return null;
    const ascent = int(i16, hhea, 4) orelse return null;
    const descent = int(i16, hhea, 6) orelse return null;
    const height = @as(i32, ascent) - descent;
    if (em == 0 or height <= 0) return null;
    return .{ .height_per_em = @as(f32, @floatFromInt(height)) / @as(f32, @floatFromInt(em)) };
}

fn start(data: []const u8, index: u32) ?usize {
    if (!std.mem.startsWith(u8, data, "ttcf")) return if (index == 0) 0 else null;
    if (index >= (int(u32, data, 8) orelse return null)) return null;
    return int(u32, data, 12 + 4 * @as(usize, index)) orelse return null;
}

/// 名前の付いた表の中身。なければ null
pub fn tableOf(data: []const u8, index: u32, tag: *const [4]u8) ?[]const u8 {
    const base = start(data, index) orelse return null;
    return table(data, base, int(u16, data, base + 4) orelse return null, tag);
}

/// 文字と字形の対応（`cmap` の形式12）の、見出しの後ろ。最初の文字、最後の文字、字形が4バイトずつ並ぶ
pub fn charGroups(cmap: []const u8) ?[]const u8 {
    for (0..int(u16, cmap, 2) orelse return null) |i| {
        const at: usize = int(u32, cmap, 4 + 8 * i + 4) orelse return null;
        if ((int(u16, cmap, at) orelse continue) != 12) continue;
        const count: usize = int(u32, cmap, at + 12) orelse return null;
        if (count > (cmap.len - at - 16) / 12) return null;
        return cmap[at + 16 ..][0 .. count * 12];
    }
    return null;
}

pub fn int(comptime T: type, data: []const u8, offset: usize) ?T {
    if (offset > data.len or data.len - offset < @sizeOf(T)) return null;
    return std.mem.readInt(T, data[offset..][0..@sizeOf(T)], .big);
}

fn table(data: []const u8, base: usize, count: u16, tag: *const [4]u8) ?[]const u8 {
    for (0..count) |i| {
        const entry = base + 12 + 16 * i;
        if (entry + 16 > data.len) return null;
        if (!std.mem.eql(u8, data[entry..][0..4], tag)) continue;
        const offset = int(u32, data, entry + 8).?;
        const len = int(u32, data, entry + 12).?;
        if (offset > data.len or data.len - offset < len) return null;
        return data[offset..][0..len];
    }
    return null;
}

test "壊れたデータで落ちない" {
    try std.testing.expectEqual(null, metrics("", 0));
    try std.testing.expectEqual(null, metrics("ttcf", 0));
    var random: std.Random.DefaultPrng = .init(1);
    var buf: [256]u8 = undefined;
    for (0..2000) |i| {
        random.random().bytes(&buf);
        if (i % 2 == 0) buf[0..4].* = "ttcf".*;
        // 小さい値を混ぜて、奥まで進ませる
        for (0..64) |k| if (random.random().boolean()) {
            buf[k * 4 ..][0..3].* = @splat(0);
        };
        _ = metrics(buf[0..random.random().uintAtMost(usize, buf.len)], random.random().uintLessThan(u32, 3));
    }
}
