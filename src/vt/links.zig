//! アプリが文字に付けたリンク（OSC 8）の行き先。文字の属性（Pen）は番号だけを持つ。
//!
//! 使われなくなったものを捨てるには画面と履歴を調べる必要があるので、それは Grid が行う。

const std = @import("std");
const Allocator = std.mem.Allocator;

/// ブラウザーに渡せる長さの目安
pub const max_len = 2083;
/// 1つの画面で覚える数。超えた分は、ただの文字になる
const max_count = 8192;
/// 満杯のとき、次に片付けを試すまでに断る数
const patience = 4096;

/// URL に使える文字。空白、全角の文字、引用符などを含まないので、起動するコマンドの引数を壊さない
pub fn isUrlChar(c: u21) bool {
    return switch (c) {
        '"', '<', '>', '\\', '^', '`', '{', '|', '}' => false,
        else => c > ' ' and c < 0x7F,
    };
}

/// 開いてよいもの。端末の出力は信用できないので、file: やアプリを起動する種類は開かない
pub fn openable(url: []const u8) bool {
    if (url.len > max_len) return false;
    const rest = for ([_][]const u8{ "https://", "http://" }) |scheme| {
        if (std.mem.startsWith(u8, url, scheme)) break url[scheme.len..];
    } else return false;
    if (rest.len == 0 or !(std.ascii.isAlphanumeric(rest[0]) or rest[0] == '[')) return false;
    for (url) |c| if (!isUrlChar(c)) return false;
    return true;
}

pub const Links = struct {
    /// 番号から 1 を引いた位置。空きは null
    urls: std.ArrayList(?[]const u8) = .empty,
    free: std.ArrayList(u16) = .empty,
    ids: std.StringHashMapUnmanaged(u16) = .empty,
    /// これだけ溜まったら片付ける
    sweep_at: usize = 1024,
    refused: usize = patience,

    pub const Used = std.StaticBitSet(max_count + 1);

    pub fn deinit(self: *Links, gpa: Allocator) void {
        for (self.urls.items) |url| if (url) |u| gpa.free(u);
        self.urls.deinit(gpa);
        self.free.deinit(gpa);
        self.ids.deinit(gpa);
    }

    pub fn get(self: *const Links, id: u16) ?[]const u8 {
        return if (id == 0 or id > self.urls.items.len) null else self.urls.items[id - 1];
    }

    pub fn find(self: *const Links, url: []const u8) ?u16 {
        return self.ids.get(url);
    }

    /// 足す前に、使っていないものを調べて sweep を呼ぶべきか
    pub fn crowded(self: *Links) bool {
        if (self.ids.count() < self.sweep_at) return false;
        if (self.ids.count() < max_count or self.refused >= patience) return true;
        self.refused += 1;
        return false;
    }

    pub fn sweep(self: *Links, gpa: Allocator, used: *const Used) void {
        for (self.urls.items, 1..) |*url, id| if (url.*) |u| if (!used.isSet(id)) {
            // 空きとして覚えられなければ、残しておく
            self.free.append(gpa, @intCast(id)) catch return;
            _ = self.ids.remove(u);
            gpa.free(u);
            url.* = null;
        };
        self.sweep_at = std.math.clamp(self.ids.count() * 2, 1024, max_count);
        self.refused = 0;
    }

    pub fn add(self: *Links, gpa: Allocator, url: []const u8) Allocator.Error!u16 {
        if (self.ids.count() >= max_count) return 0;
        try self.ids.ensureUnusedCapacity(gpa, 1);
        try self.urls.ensureUnusedCapacity(gpa, 1);
        const copy = try gpa.dupe(u8, url);
        const id = self.free.pop() orelse id: {
            self.urls.appendAssumeCapacity(null);
            break :id @as(u16, @intCast(self.urls.items.len));
        };
        self.urls.items[id - 1] = copy;
        self.ids.putAssumeCapacity(copy, id);
        return id;
    }
};

const testing = std.testing;

test openable {
    for ([_][]const u8{ "https://example.com/a?b=c&d=(e)#f", "http://localhost:8080", "http://[::1]/" }) |url| try testing.expect(openable(url));
    for ([_][]const u8{
        "",                     "https://",            "https:///etc",     "file:///etc/passwd",
        "ms-msdt:/id",          "javascript:alert(1)", "https://a/\" --x", "https://a/\x1b[0m",
        "https://日本/",
        "HTTPS://example.com/", "https://-a",
    }) |url| try testing.expect(!openable(url));
    const long: [max_len]u8 = @splat('x');
    try testing.expect(!openable("https://a/" ++ long));
}
