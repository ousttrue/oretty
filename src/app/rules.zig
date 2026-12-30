//! タブのいる場所（フォルダ、SSH の先、題名）によって、配色と印を決める規則。設定では `[[rules]]`。
//!
//! 接続先の名前と題名は、端末の出力から取るので信用できない。見た目を変えることだけに使う。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const toml = @import("toml.zig");
const schemes = @import("schemes.zig");
const Problems = @import("problems.zig").Problems;
const narrow = @import("../vt/width.zig").narrow;

/// 条件は空なら見ない。2つ以上書けば、すべてに合うときだけ使う
pub const Rule = struct {
    cwd: []const u8 = "",
    host: []const u8 = "",
    title: []const u8 = "",
    scheme: ?schemes.Name = null,
    mark: []const u8 = "",
};

pub const max_mark_cells = 2;
/// 見えない文字を重ねて、際限なく長くできないようにする
pub const max_mark_bytes = 32;

/// タブの今の様子
pub const Place = struct {
    /// この機械での作業フォルダ
    cwd: ?[]const u8 = null,
    /// SSH の先などの、ほかの機械の名前
    host: ?[]const u8 = null,
    title: []const u8 = "",
    /// 利用者が付けたタブ名
    name: []const u8 = "",
};

/// 最初に合ったもの
pub fn find(rules: []const Rule, place: Place, home: []const u8, windows: bool) ?*const Rule {
    for (rules) |*rule| {
        if (rule.cwd.len > 0 and !inFolder(rule.cwd, place.cwd orelse continue, home, windows)) continue;
        if (rule.host.len > 0 and !glob(rule.host, place.host orelse continue, .text)) continue;
        if (rule.title.len > 0 and !glob(rule.title, place.title, .text) and !glob(rule.title, place.name, .text)) continue;
        return rule;
    }
    return null;
}

const Compare = enum {
    /// 英字の大文字と小文字を区別しない
    text,
    /// 同じく区別せず、`/` と `\` も同じとみなす
    windows_path,
    exact,

    fn same(self: Compare, a: u8, b: u8) bool {
        if (self == .windows_path and isSeparator(a) and isSeparator(b)) return true;
        return if (self == .exact) a == b else std.ascii.toLower(a) == std.ascii.toLower(b);
    }
};

fn isSeparator(c: u8) bool {
    return c == '/' or c == '\\';
}

/// `*` は、区切りも含めて何文字にでも合う
fn glob(pattern: []const u8, text: []const u8, compare: Compare) bool {
    var p: usize = 0;
    var t: usize = 0;
    // 合わなければ、最後の * が1文字多く受け持ったことにしてやり直す
    var star: ?usize = null;
    var from: usize = 0;
    while (t < text.len) {
        if (p < pattern.len and pattern[p] == '*') {
            star = p;
            from = t;
            p += 1;
        } else if (p < pattern.len and compare.same(pattern[p], text[t])) {
            p += 1;
            t += 1;
        } else if (star) |s| {
            p = s + 1;
            from += 1;
            t = from;
        } else return false;
    }
    return std.mem.trimStart(u8, pattern[p..], "*").len == 0;
}

/// そのフォルダか、その下にいるか
fn inFolder(given: []const u8, full: []const u8, home: []const u8, windows: bool) bool {
    const compare: Compare = if (windows) .windows_path else .exact;
    var pattern = given;
    var path = full;
    if (pattern[0] == '~' and (pattern.len == 1 or isSeparator(pattern[1]))) {
        const base = std.mem.trimEnd(u8, home, "/\\");
        if (base.len == 0 or path.len < base.len) return false;
        for (base, path[0..base.len]) |a, b| if (!compare.same(a, b)) return false;
        path = path[base.len..];
        if (path.len > 0 and !isSeparator(path[0])) return false;
        pattern = pattern[1..];
    }
    // 「a/**」「a/*」「a/」は「a」と同じ
    const folder = std.mem.trimEnd(u8, pattern, "*");
    if (folder.len == 0 or isSeparator(folder[folder.len - 1])) pattern = std.mem.trimEnd(u8, folder, "/\\");
    for (0..path.len + 1) |end| {
        const boundary = end == path.len or path[end] == '/' or (windows and path[end] == '\\');
        if (boundary and glob(pattern, path[0..end], compare)) return true;
    }
    return false;
}

// ---- 設定 ----

pub fn read(arena: Allocator, value: toml.Value, problems: *Problems) Allocator.Error![]const Rule {
    const wrong = "rules は [[rules]] の見出しで始めて書きます";
    if (value.data != .array) {
        try problems.add(.err, value.line, wrong, .{});
        return &.{};
    }
    var out: std.ArrayList(Rule) = .empty;
    for (value.data.array.items.items) |item| {
        if (item.data != .table) {
            try problems.add(.err, item.line, wrong, .{});
            continue;
        }
        try out.append(arena, try readRule(arena, item, problems));
    }
    return out.items;
}

fn readRule(arena: Allocator, item: toml.Value, problems: *Problems) Allocator.Error!Rule {
    var rule: Rule = .{};
    var it = item.data.table.entries.iterator();
    while (it.next()) |entry| {
        const name = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        const field = std.meta.stringToEnum(std.meta.FieldEnum(Rule), name) orelse {
            try problems.add(.err, value.line, "知らない項目です: rules.{s}", .{name});
            continue;
        };
        if (value.data != .string) {
            try problems.add(.err, value.line, "rules.{s} は文字列で書きます", .{name});
            continue;
        }
        const text = value.data.string;
        switch (field) {
            .scheme => rule.scheme = std.meta.stringToEnum(schemes.Name, text) orelse {
                try problems.add(.err, value.line, "知らない配色です: {s}", .{text});
                continue;
            },
            .mark => if (fitsMark(text)) {
                rule.mark = try arena.dupe(u8, text);
            } else try problems.add(.err, value.line, "rules.mark は、全角1文字か半角2文字までです", .{}),
            inline else => |tag| @field(rule, @tagName(tag)) = try arena.dupe(u8, text),
        }
    }
    if (rule.cwd.len + rule.host.len + rule.title.len == 0) {
        try problems.add(.err, item.line, "rules には、cwd、host、title のどれかが要ります", .{});
    }
    return rule;
}

fn fitsMark(text: []const u8) bool {
    if (text.len > max_mark_bytes) return false;
    var cells: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| {
        if (c < 0x20 or (c >= 0x7F and c < 0xA0)) return false;
        cells += narrow(c);
    }
    return cells <= max_mark_cells;
}

pub fn writeToml(rules: []const Rule, w: *Writer) Writer.Error!void {
    for (rules) |rule| {
        try w.writeAll("[[rules]]\n");
        inline for (comptime std.meta.fieldNames(Rule)) |name| {
            const value = @field(rule, name);
            const text: []const u8 = if (@TypeOf(value) == ?schemes.Name) (if (value) |v| @tagName(v) else "") else value;
            if (text.len > 0) {
                try w.writeAll(name ++ " = ");
                try toml.writeString(w, text);
                try w.writeByte('\n');
            }
        }
        try w.writeByte('\n');
    }
}

// ---- テスト ----

const testing = std.testing;

test glob {
    for ([_][2][]const u8{ .{ "prod-*", "PROD-1" }, .{ "*", "" }, .{ "*@db*", "me@db1: ~" }, .{ "a*b*c", "aXbXbc" }, .{ "漢*", "漢字" } }) |case| {
        try testing.expect(glob(case[0], case[1], .text));
    }
    for ([_][2][]const u8{ .{ "prod-*", "my-prod-1" }, .{ "a", "" }, .{ "", "a" }, .{ "a*b", "abc" } }) |case| {
        try testing.expect(!glob(case[0], case[1], .text));
    }
}

test inFolder {
    const yes = [_][2][]const u8{
        .{ "~/work", "/home/u/work" },    .{ "~/work", "/home/u/work/a/b" }, .{ "~/work/**", "/home/u/work" },
        .{ "~/work/", "/home/u/work/a" }, .{ "~/*/api", "/home/u/x/api/s" }, .{ "~", "/home/u" },
        .{ "/", "/etc" },                 .{ "/srv/a*", "/srv/abc/d" },      .{ "*/api", "/x/y/api" },
    };
    for (yes) |case| try testing.expect(inFolder(case[0], case[1], "/home/u", false));
    const no = [_][2][]const u8{
        .{ "~/work", "/home/u/workshop" }, .{ "~/work", "/home/u" }, .{ "~", "/home/user" },
        .{ "~/Work", "/home/u/work" },     .{ "/a", "/b/a" },
    };
    for (no) |case| try testing.expect(!inFolder(case[0], case[1], "/home/u", false));
    try testing.expect(!inFolder("~/a", "/a", "", false));
    try testing.expect(inFolder("~/Work", "C:\\Users\\u\\work\\a", "C:\\Users\\u", true));
    try testing.expect(inFolder("c:/ghq", "C:\\ghq", "", true));
}

test "上から順に、すべての条件に合うものを使う" {
    const rules = [_]Rule{
        .{ .host = "prod-*", .title = "*root*", .mark = "1" },
        .{ .host = "prod-*", .mark = "2" },
        .{ .cwd = "/w", .mark = "3" },
        .{ .title = "db", .mark = "4" },
    };
    const mark = struct {
        fn f(place: Place) []const u8 {
            return if (find(&rules, place, "", false)) |rule| rule.mark else "";
        }
    }.f;
    try testing.expectEqualStrings("1", mark(.{ .host = "prod-1", .title = "root@prod-1" }));
    try testing.expectEqualStrings("2", mark(.{ .host = "prod-1", .title = "me", .cwd = "/w" }));
    try testing.expectEqualStrings("3", mark(.{ .cwd = "/w/a", .title = "db" }));
    try testing.expectEqualStrings("4", mark(.{ .title = "sh", .name = "DB" }));
    try testing.expectEqualStrings("", mark(.{}));
}

test fitsMark {
    for ([_][]const u8{ "", "🔥", "本", "PR", "❤\u{FE0F}", "é" }) |ok| try testing.expect(fitsMark(ok));
    for ([_][]const u8{ "🔥1", "PRD", "\x1b", "\u{85}", "a" ++ "\u{301}" ++ "\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}\u{301}" }) |bad| try testing.expect(!fitsMark(bad));
}
