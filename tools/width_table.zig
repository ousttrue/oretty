//! Unicode の公開データから src/vt/width_table.zig を作る。`zig build width-table` で動かす。
//!
//! 引数: EastAsianWidth.txt DerivedGeneralCategory.txt 出力先

const std = @import("std");

const Width = enum(u2) { zero, narrow, wide, ambiguous };
const count = 0x110000;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) return error.Usage;
    const widths = try arena.alloc(Width, count);
    // どの行にもない文字は N（中立）で、1セル
    @memset(widths, .narrow);

    var lines: Lines = .{ .rest = try read(arena, io, args[1]) };
    while (try lines.next()) |line| {
        const width: Width = if (is(line.value, &.{ "W", "F" }))
            .wide
        else if (is(line.value, &.{"A"}))
            .ambiguous
        else if (is(line.value, &.{ "N", "Na", "H" }))
            .narrow
        else
            return error.UnknownValue;
        @memset(widths[line.first .. line.last + 1], width);
    }
    // 罫線とブロック要素は、端末の慣例と ConPTY に合わせて、曖昧幅にしない
    @memset(widths[0x2500..0x25A0], .narrow);

    lines = .{ .rest = try read(arena, io, args[2]) };
    while (try lines.next()) |line| {
        // 前の文字に付く記号と、見えない制御用の文字
        if (is(line.value, &.{ "Mn", "Me", "Cf" })) @memset(widths[line.first .. line.last + 1], .zero);
    }
    widths[0xAD] = .narrow; // ソフトハイフンだけは、見える文字として扱う

    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll(
        \\//! `zig build width-table` で作ったもの。手で直さない。
        \\//! 元のデータは third_party/unicode（Unicode 16.0.0、Unicode License V3）。
        \\
        \\pub const Width = enum(u2) { zero, narrow, wide, ambiguous };
        \\
        \\/// 始まりの文字と、そこから次の行の手前までの幅
        \\pub const Range = struct { u21, Width };
        \\
        \\pub const ranges = [_]Range{
        \\
    );
    for (widths, 0..) |width, c| {
        if (c == 0 or width != widths[c - 1]) try w.print("    .{{ 0x{X:0>4}, .{s} }},\n", .{ c, @tagName(width) });
    }
    try w.writeAll("};\n");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[3], .data = out.written() });
}

fn read(arena: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 * 1024 * 1024));
}

fn is(value: []const u8, names: []const []const u8) bool {
    for (names) |name| if (std.mem.eql(u8, value, name)) return true;
    return false;
}

/// `始まり..終わり ; 値 # 注釈` の並び
const Lines = struct {
    rest: []const u8,

    const Line = struct { first: u21, last: u21, value: []const u8 };

    fn next(self: *Lines) !?Line {
        while (self.rest.len > 0) {
            const end = std.mem.indexOfScalar(u8, self.rest, '\n') orelse self.rest.len;
            const whole = self.rest[0..end];
            self.rest = self.rest[@min(end + 1, self.rest.len)..];
            const comment = std.mem.indexOfScalar(u8, whole, '#') orelse whole.len;
            const line = std.mem.trim(u8, whole[0..comment], " \t\r");
            if (line.len == 0) continue;
            const semicolon = std.mem.indexOfScalar(u8, line, ';') orelse return error.BadLine;
            const range = std.mem.trim(u8, line[0..semicolon], " ");
            const dots = std.mem.indexOf(u8, range, "..");
            const first = try std.fmt.parseInt(u21, range[0 .. dots orelse range.len], 16);
            const last = if (dots) |d| try std.fmt.parseInt(u21, range[d + 2 ..], 16) else first;
            if (last < first or last >= count) return error.BadLine;
            return .{ .first = first, .last = last, .value = std.mem.trim(u8, line[semicolon + 1 ..], " ") };
        }
        return null;
    }
};
