//! 導入済みのフォントを、名前から探す。OS の fontconfig を実行時に読み込んで使う。

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Found = struct {
    path: []const u8,
    /// .ttc の中の番号
    index: u32,
};

pub const default_families = [_][]const u8{ "monospace", "DejaVu Sans Mono" };
/// 等幅の指定で、日本語のないものが返ることがある
pub const japanese_families = [_][]const u8{ "monospace:lang=ja", "sans-serif:lang=ja" };
pub const symbol_families = [_][]const u8{ "Noto Color Emoji", "Noto Emoji", "Symbola", "Noto Sans Symbols 2", "Noto Sans Symbols", "Noto Sans Math", "DejaVu Sans" };

/// 標準の太さのものを探す。結果は arena に置く
pub fn find(arena: Allocator, env: *const std.process.Environ.Map, family: []const u8) ?Found {
    _ = env;
    const fc = load() orelse return null;
    const generic = std.mem.startsWith(u8, family, "monospace") or std.mem.startsWith(u8, family, "sans-serif");
    const name = arena.dupeSentinel(u8, family, 0) catch return null;
    // 利用者が書いた名前は、記号を含んでいても名前として扱う
    const pattern = if (generic) fc.parse(name) orelse return null else blk: {
        const p = fc.create() orelse return null;
        _ = fc.addString(p, "family", name);
        break :blk p;
    };
    defer fc.destroy(pattern);
    _ = fc.substitute(null, pattern, 0);
    fc.defaults(pattern);
    var result: c_int = 0;
    const match = fc.match(null, pattern, &result) orelse return null;
    defer fc.destroy(match);

    if (!generic) {
        // 見つからないと、別のフォントが返る
        var i: c_int = 0;
        while (true) : (i += 1) {
            var got: ?[*:0]const u8 = null;
            if (fc.getString(match, "family", i, &got) != 0) return null;
            if (std.ascii.eqlIgnoreCase(std.mem.span(got orelse return null), family)) break;
        }
    }
    var file: ?[*:0]const u8 = null;
    if (fc.getString(match, "file", 0, &file) != 0) return null;
    var index: c_int = 0;
    _ = fc.getInteger(match, "index", 0, &index);
    return .{
        .path = arena.dupe(u8, std.mem.span(file orelse return null)) catch return null,
        // 上の16ビットは、可変フォントの種類の番号
        .index = @as(u32, @bitCast(index)) & 0xFFFF,
    };
}

pub const Named = struct { name: []const u8, path: []const u8, index: u32 };

/// すべての太さを並べる。`find` で見つかる名前で返す
pub fn all(arena: Allocator, env: *const std.process.Environ.Map) Allocator.Error![]const Named {
    _ = env;
    const fc = load() orelse return &.{};
    const pattern = fc.create() orelse return &.{};
    defer fc.destroy(pattern);
    const wanted = fc.objects() orelse return &.{};
    defer fc.destroyObjects(wanted);
    for ([_][*:0]const u8{ "family", "file", "index" }) |name| _ = fc.addObject(wanted, name);
    const set = fc.list(null, pattern, wanted) orelse return &.{};
    defer fc.destroySet(set);
    var out: std.ArrayList(Named) = .empty;
    const fonts = set.fonts orelse return &.{};
    for (fonts[0..@intCast(@max(0, set.count))]) |font| {
        var name: ?[*:0]const u8 = null;
        var file: ?[*:0]const u8 = null;
        var index: c_int = 0;
        if (fc.getString(font, "family", 0, &name) != 0 or fc.getString(font, "file", 0, &file) != 0) continue;
        _ = fc.getInteger(font, "index", 0, &index);
        try out.append(arena, .{
            .name = try arena.dupe(u8, std.mem.span(name orelse continue)),
            .path = try arena.dupe(u8, std.mem.span(file orelse continue)),
            .index = @as(u32, @bitCast(index)) & 0xFFFF,
        });
    }
    return out.items;
}

const Pattern = opaque {};
const Objects = opaque {};
const FontSet = extern struct { count: c_int, capacity: c_int, fonts: ?[*]*Pattern };

const Fontconfig = struct {
    parse: *const fn ([*:0]const u8) callconv(.c) ?*Pattern,
    create: *const fn () callconv(.c) ?*Pattern,
    destroy: *const fn (*Pattern) callconv(.c) void,
    addString: *const fn (*Pattern, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    substitute: *const fn (?*anyopaque, *Pattern, c_int) callconv(.c) c_int,
    defaults: *const fn (*Pattern) callconv(.c) void,
    match: *const fn (?*anyopaque, *Pattern, *c_int) callconv(.c) ?*Pattern,
    getString: *const fn (*Pattern, [*:0]const u8, c_int, *?[*:0]const u8) callconv(.c) c_int,
    getInteger: *const fn (*Pattern, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
    objects: *const fn () callconv(.c) ?*Objects,
    addObject: *const fn (*Objects, [*:0]const u8) callconv(.c) c_int,
    destroyObjects: *const fn (*Objects) callconv(.c) void,
    list: *const fn (?*anyopaque, *Pattern, *Objects) callconv(.c) ?*FontSet,
    destroySet: *const fn (*FontSet) callconv(.c) void,

    const names = .{
        .parse = "FcNameParse",
        .create = "FcPatternCreate",
        .destroy = "FcPatternDestroy",
        .addString = "FcPatternAddString",
        .substitute = "FcConfigSubstitute",
        .defaults = "FcDefaultSubstitute",
        .match = "FcFontMatch",
        .getString = "FcPatternGetString",
        .getInteger = "FcPatternGetInteger",
        .objects = "FcObjectSetCreate",
        .addObject = "FcObjectSetAdd",
        .destroyObjects = "FcObjectSetDestroy",
        .list = "FcFontList",
        .destroySet = "FcFontSetDestroy",
    };
};

var loaded: ?Fontconfig = null;

/// 一度読んだら、終わるまで持つ。メインスレッドだけが使う
fn load() ?*const Fontconfig {
    if (loaded == null) {
        var lib = std.DynLib.open("libfontconfig.so.1") catch return null;
        var fc: Fontconfig = undefined;
        inline for (@typeInfo(@TypeOf(Fontconfig.names)).@"struct".field_names) |field| {
            @field(fc, field) = lib.lookup(@TypeOf(@field(fc, field)), @field(Fontconfig.names, field)) orelse {
                lib.close();
                return null;
            };
        }
        loaded = fc;
    }
    return &loaded.?;
}

test find {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env: std.process.Environ.Map = .init(a);
    const found = find(a, &env, "monospace") orelse return error.SkipZigTest;
    const data = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, found.path, a, .limited(128 << 20));
    const m = @import("font_file.zig").metrics(data, found.index).?;
    try std.testing.expect(m.height_per_em > 0.8 and m.height_per_em < 2);
    try std.testing.expectEqual(null, find(a, &env, "no such font: 12-3"));
}
