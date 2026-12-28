//! 個人辞書とシステム辞書をまとめ、engine に渡す窓口にする。

const std = @import("std");
const Allocator = std.mem.Allocator;
const dict = @import("dict.zig");
const engine = @import("engine.zig");
const UserDict = @import("user_dict.zig").UserDict;

pub const Dictionaries = struct {
    gpa: Allocator,
    user: UserDict,
    /// 設定に書かれた順
    system: std.ArrayList(dict.Dict) = .empty,

    /// `user` を引き取る。
    pub fn init(gpa: Allocator, user: UserDict) Dictionaries {
        return .{ .gpa = gpa, .user = user };
    }

    pub fn deinit(self: *Dictionaries) void {
        self.clearSystem();
        self.system.deinit(self.gpa);
        self.user.deinit();
        self.* = undefined;
    }

    pub fn addSystemFile(self: *Dictionaries, io: std.Io, path: []const u8) !void {
        var loaded: dict.Dict = try .loadFile(self.gpa, io, path);
        errdefer loaded.deinit(self.gpa);
        try self.system.append(self.gpa, loaded);
    }

    /// 設定を読み直すときに、`addSystemFile` の前に呼ぶ。
    pub fn clearSystem(self: *Dictionaries) void {
        for (self.system.items) |*d| d.deinit(self.gpa);
        self.system.clearRetainingCapacity();
    }

    /// `self` は結果より長く、同じ場所に置いておくこと。
    pub fn interface(self: *Dictionaries) engine.Dictionary {
        return .{ .ptr = self, .vtable = &.{ .search = search, .complete = complete, .learn = learn, .purge = purge } };
    }

    fn search(ptr: *anyopaque, tier: engine.Tier, query: dict.Query, out: *dict.Candidates) Allocator.Error!void {
        const self: *Dictionaries = @ptrCast(@alignCast(ptr));
        switch (tier) {
            .user => try self.user.search(query, out),
            .system => for (self.system.items) |*d| try d.search(query, out),
        }
    }

    fn complete(ptr: *anyopaque, arena: Allocator, prefix: []const u8, out: *std.ArrayList([]const u8)) Allocator.Error!void {
        const self: *Dictionaries = @ptrCast(@alignCast(ptr));
        try self.user.complete(arena, prefix, out);
    }

    fn learn(ptr: *anyopaque, query: dict.Query, candidate: dict.Candidate) Allocator.Error!void {
        const self: *Dictionaries = @ptrCast(@alignCast(ptr));
        try self.user.learn(query, candidate);
    }

    fn purge(ptr: *anyopaque, query: dict.Query, candidate: dict.Candidate) Allocator.Error!void {
        const self: *Dictionaries = @ptrCast(@alignCast(ptr));
        try self.user.purge(query, candidate);
    }
};

test "確定した候補が、次の変換で先頭に出る" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "L", .data = ";; okuri-ari entries.\nかk /書/掛/\n;; okuri-nasi entries.\nかんじ /漢字/感じ/\n" });
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/L", .{&tmp.sub_path});

    var dictionaries: Dictionaries = .init(testing.allocator, try .init(testing.allocator, "unused"));
    defer dictionaries.deinit();
    try dictionaries.addSystemFile(io, path);
    try testing.expectError(error.FileNotFound, dictionaries.addSystemFile(io, "no-such-file"));

    var env: engine.Env = .{
        .table = try .init(testing.allocator, .jp, &.{}),
        .options = .{},
        .dictionary = dictionaries.interface(),
    };
    defer env.table.deinit();
    var e: engine.Engine = .init(testing.allocator, &env);
    defer e.deinit();
    e.mode = .hiragana;

    for ([_]struct { []const u8, usize, []const u8 }{
        .{ "Kanji", 1, "感じ" },
        .{ "Kanji", 0, "感じ" },
        .{ "KaKu", 0, "書く" },
        .{ "KaKe", 1, "掛け" },
        .{ "KaKu", 0, "書く" }, // 「け」で「掛」を選んでも、「く」では「書」が先
        .{ "KaKe", 0, "掛け" },
    }) |case| {
        for (case[0]) |c| _ = try e.feed(.{ .char = c });
        if (e.state == .preedit) _ = try e.feed(.{ .action = .@"skk.start_henkan" });
        for (0..case[1]) |_| _ = try e.feed(.{ .action = .@"skk.next_candidate" });
        const result = try e.feed(.{ .action = .@"skk.kakutei" });
        try testing.expectEqualStrings(case[2], result.commit);
    }

    // 消すと、システム辞書の順に戻る
    for ("Kanji") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.start_henkan" });
    try e.deleteCandidate();
    for ("Kanji") |c| _ = try e.feed(.{ .char = c });
    _ = try e.feed(.{ .action = .@"skk.start_henkan" });
    try testing.expectEqualStrings("漢字", e.view().candidate.?.word);
}
