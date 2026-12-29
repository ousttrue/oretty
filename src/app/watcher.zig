//! ファイルが書き換えられたことを、更新時刻などを見比べて知る。
//!
//! OS の通知は使わない。ファイルの置き換え、リンク、ネットワーク上の場所で動きが違うため。

const std = @import("std");
const Io = std.Io;

pub const Watcher = struct {
    /// null なら何も見ない
    path: ?[]const u8,
    /// 最後に読んだときの状態。null ならファイルがない
    known: ?Stamp = null,
    /// 書き換えに気づいたときの状態
    pending: ?Pending = null,
    /// 次に見る時刻（秒）
    next: f64 = 0,

    const interval = 1.0;
    /// 書いている途中を読まないように、この間変わらないのを待つ
    const settle = 0.2;

    const Stamp = struct { mtime: i96, size: u64, inode: Io.File.INode };
    const Pending = struct { stamp: ?Stamp };

    /// ファイルを読む前に作る。後だと、読んでから作るまでの書き換えを見落とす
    pub fn init(io: Io, path: ?[]const u8) Watcher {
        var self: Watcher = .{ .path = path };
        if (path) |p| self.known = look(io, p) catch null;
        return self;
    }

    /// 前に true を返してから書き換えられていれば true
    pub fn poll(self: *Watcher, io: Io, now: f64) bool {
        const path = self.path orelse return false;
        if (now < self.next) return false;
        self.next = now + interval;
        // 保存中で開けないだけかもしれないので、後でまた見る
        const stamp = look(io, path) catch return false;
        if (std.meta.eql(stamp, self.known)) {
            self.pending = null;
            return false;
        }
        if (self.pending) |pending| if (std.meta.eql(stamp, pending.stamp)) {
            self.known = stamp;
            self.pending = null;
            return true;
        };
        self.pending = .{ .stamp = stamp };
        self.next = now + settle;
        return false;
    }

    /// ファイルを読む直前に呼ぶ。ここまでの書き換えは、もう知らせない
    pub fn catchUp(self: *Watcher, io: Io) void {
        const path = self.path orelse return;
        self.known = look(io, path) catch return;
        self.pending = null;
    }

    fn look(io: Io, path: []const u8) !?Stamp {
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        return .{ .mtime = stat.mtime.nanoseconds, .size = stat.size, .inode = stat.inode };
    }
};

test "書き換え、作成、削除に、落ち着いてから気づく" {
    const testing = std.testing;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/config.toml", .{&tmp.sub_path});
    var w: Watcher = .init(io, path);
    try testing.expect(!w.poll(io, 0));

    // 作成。間隔が来るまで見ず、見つけても少し待つ
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "a" });
    try testing.expect(!w.poll(io, 0.5));
    try testing.expect(!w.poll(io, 1));
    try testing.expect(!w.poll(io, 1.1));
    try testing.expect(w.poll(io, 1.3));
    try testing.expect(!w.poll(io, 10));

    // 待っている間にまた書かれたら、待ち直す
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "ab" });
    try testing.expect(!w.poll(io, 20));
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "abc" });
    try testing.expect(!w.poll(io, 20.3));
    try testing.expect(w.poll(io, 20.6));

    // 別のファイルに置き換える保存
    try tmp.dir.writeFile(io, .{ .sub_path = "new", .data = "xyz" });
    try tmp.dir.rename("new", tmp.dir, "config.toml", io);
    try testing.expect(!w.poll(io, 30));
    try testing.expect(w.poll(io, 31));

    try tmp.dir.deleteFile(io, "config.toml");
    try testing.expect(!w.poll(io, 40));
    try testing.expect(w.poll(io, 41));

    // 自分で書いて、すぐ読み直したとき
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "mine" });
    w.catchUp(io);
    try testing.expect(!w.poll(io, 43));
    try testing.expect(!w.poll(io, 45));
    try tmp.dir.deleteFile(io, "config.toml");
    w.catchUp(io);

    // 作ってすぐ消えたものは、なかったことにする
    try tmp.dir.writeFile(io, .{ .sub_path = "config.toml", .data = "a" });
    try testing.expect(!w.poll(io, 50));
    try tmp.dir.deleteFile(io, "config.toml");
    try testing.expect(!w.poll(io, 51));
    try testing.expect(!w.poll(io, 60));

    var nothing: Watcher = .init(io, null);
    try testing.expect(!nothing.poll(io, 0));
}
