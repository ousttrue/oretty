//! 自分を最新のビルドに入れ替える。通信するのは、利用者が頼んだときだけ。
//!
//! 動いたままダウンロードし、確かめ、実行ファイルを入れ替えるところまで済ませる。終わって起動し直すのは呼び出し側。
//! 動いている実行ファイルは上書きできないが、名前は変えられる。よけた古いものは、次に起動したときに消す。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const Environ = std.process.Environ;

const windows = builtin.os.tag == .windows;
const archive_name = if (windows) "oretty-windows-x86_64.zip" else "oretty-linux-x86_64.tar.gz";
const exe_name = if (windows) "oretty.exe" else "oretty";
/// 配布するフォルダにだけある。自分でビルドしたものにはない
const version_name = "VERSION.txt";
const sums_name = "SHA256SUMS.txt";
const old_prefix = ".oretty-old-";
const new_prefix = ".oretty-new-";

const max_text = 4096;
const max_archive = 48 * 1024 * 1024;

pub const Package = struct {
    /// 例: oretty 0.2.0 (f24ea29) 2026-12-29 06:30 UTC
    version: []const u8,
    archive: []const u8,

    fn deinit(self: *Package, gpa: Allocator) void {
        gpa.free(self.version);
        gpa.free(self.archive);
    }
};

/// 今の版。配布したものでなければ null
pub fn installedVersion(gpa: Allocator, io: Io, folder: []const u8) ?[]const u8 {
    var dir = Dir.cwd().openDir(io, folder, .{}) catch return null;
    defer dir.close(io);
    const text = dir.readFileAlloc(io, version_name, gpa, .limited(max_text)) catch return null;
    defer gpa.free(text);
    return gpa.dupe(u8, std.mem.trim(u8, text, " \r\n")) catch null;
}

/// 前の更新でよけたものを消す。ほかの oretty がまだ使っていれば、次の機会に消す
pub fn cleanUp(io: Io, folder: []const u8) void {
    var dir = Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch return) |entry| {
        if (entry.kind != .directory) continue;
        if (std.mem.startsWith(u8, entry.name, old_prefix) or std.mem.startsWith(u8, entry.name, new_prefix)) {
            dir.deleteTree(io, entry.name) catch {};
        }
    }
}

pub const Updater = struct {
    gpa: Allocator,
    io: Io,
    env: *const Environ.Map,
    /// 末尾に / は付けない
    url: []const u8,
    /// 終わったことを知らせる。別のスレッドから呼ばれる
    wake: *const fn () callconv(.c) void,
    task: ?Io.Future(Outcome) = null,
    done: std.atomic.Value(bool) = .init(false),
    /// 確かめ終えて、入れ替えを待つもの
    package: ?Package = null,

    pub const Outcome = union(enum) {
        latest,
        ready,
        failed: anyerror,
        found: Package,
    };

    /// ダウンロード中なら止める
    pub fn deinit(self: *Updater) void {
        if (self.task) |*task| switch (task.cancel(self.io)) {
            .found => |found| {
                var package = found;
                package.deinit(self.gpa);
            },
            else => {},
        };
        if (self.package) |*package| package.deinit(self.gpa);
        self.* = undefined;
    }

    pub fn busy(self: *const Updater) bool {
        return self.task != null;
    }

    /// `current` は終わるまで残しておくこと
    pub fn start(self: *Updater, current: []const u8) !void {
        std.debug.assert(self.task == null);
        self.done.store(false, .release);
        self.task = try self.io.concurrent(work, .{ self, current });
    }

    /// 終わっていれば結果を返す。`ready` なら `package` に入っている
    pub fn poll(self: *Updater) ?Outcome {
        if (self.task == null or !self.done.load(.acquire)) return null;
        const outcome = self.task.?.await(self.io);
        self.task = null;
        if (outcome != .found) return outcome;
        if (self.package) |*old| old.deinit(self.gpa);
        self.package = outcome.found;
        return .ready;
    }

    fn work(self: *Updater, current: []const u8) Outcome {
        const outcome: Outcome = if (self.download(current)) |found|
            if (found) |package| .{ .found = package } else .latest
        else |err|
            .{ .failed = err };
        self.done.store(true, .release);
        self.wake();
        return outcome;
    }

    /// 同じ版なら null
    fn download(self: *Updater, current: []const u8) !?Package {
        var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var client: std.http.Client = .{ .allocator = self.gpa, .io = self.io };
        defer client.deinit();
        try client.initDefaultProxies(arena, self.env);

        const version = std.mem.trim(u8, try self.get(arena, &client, version_name, max_text), " \r\n");
        if (!validVersion(version)) return error.UnexpectedAnswer;
        if (std.mem.eql(u8, version, current)) return null;
        const sums = try self.get(arena, &client, sums_name, max_text);
        const expected = findSum(sums, archive_name) orelse return error.UnexpectedAnswer;
        const archive = try self.get(arena, &client, archive_name, max_archive);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(archive, &digest, .{});
        if (!std.mem.eql(u8, &digest, &expected)) return error.ChecksumMismatch;

        const kept = try self.gpa.dupe(u8, version);
        errdefer self.gpa.free(kept);
        return .{ .version = kept, .archive = try self.gpa.dupe(u8, archive) };
    }

    fn get(self: *Updater, arena: Allocator, client: *std.http.Client, name: []const u8, limit: usize) ![]const u8 {
        const url = try std.fmt.allocPrint(arena, "{s}/{s}", .{ self.url, name });
        const buf = try arena.alloc(u8, limit);
        var writer: Io.Writer = .fixed(buf);
        const result = client.fetch(.{
            .location = .{ .url = url },
            .response_writer = &writer,
            // 別の場所へは付いていかない
            .redirect_behavior = .unhandled,
            // 途中で古いものが混ざらないようにする
            .extra_headers = &.{.{ .name = "cache-control", .value = "no-cache" }},
        }) catch |err| {
            // 大きすぎるときも WriteFailed になる。404 のページなどで起こる
            if (writer.end == buf.len) return error.UnexpectedAnswer;
            return err;
        };
        if (result.status != .ok) return error.UnexpectedAnswer;
        return writer.buffered();
    }

    /// 取ってあるものを `folder` に入れる。失敗したら、元のまま
    pub fn install(self: *Updater, folder: []const u8) !void {
        const package = self.package orelse return error.NothingToInstall;
        const io = self.io;
        var dir = try Dir.cwd().openDir(io, folder, .{});
        defer dir.close(io);
        var random: [8]u8 = undefined;
        io.random(&random);
        const suffix = std.fmt.bytesToHex(random, .lower);
        const staging_name = new_prefix ++ suffix;
        try dir.createDir(io, staging_name, .default_dir);
        defer dir.deleteTree(io, staging_name) catch {};
        var staging = try dir.openDir(io, staging_name, .{});
        defer staging.close(io);
        try extract(io, staging, package.archive);

        var fresh = try staging.openDir(io, "oretty", .{ .iterate = true });
        defer fresh.close(io);
        const version = try fresh.readFileAlloc(io, version_name, self.gpa, .limited(max_text));
        defer self.gpa.free(version);
        if (!std.mem.eql(u8, std.mem.trim(u8, version, " \r\n"), package.version)) return error.UnexpectedAnswer;
        // この環境で動かないものに入れ替えると、戻せなくなる
        const exe = try std.fs.path.join(self.gpa, &.{ folder, staging_name, "oretty", exe_name });
        defer self.gpa.free(exe);
        const tried = std.process.run(self.gpa, io, .{
            .argv = &.{ exe, "--version" },
            .stdout_limit = .limited(max_text),
            .stderr_limit = .limited(max_text),
            .timeout = .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } },
        }) catch return error.NewVersionDoesNotRun;
        defer self.gpa.free(tried.stdout);
        defer self.gpa.free(tried.stderr);
        if (tried.term != .exited or tried.term.exited != 0) return error.NewVersionDoesNotRun;

        var names: std.ArrayList([]const u8) = .empty;
        defer {
            for (names.items) |name| self.gpa.free(name);
            names.deinit(self.gpa);
        }
        var it = fresh.iterate();
        while (try it.next(io)) |entry| {
            if (std.mem.eql(u8, entry.name, version_name)) continue;
            try names.ensureUnusedCapacity(self.gpa, 1);
            names.appendAssumeCapacity(try self.gpa.dupe(u8, entry.name));
        }
        // 途中で電源が切れても、もう一度更新できるように、版は最後に替える
        try names.ensureUnusedCapacity(self.gpa, 1);
        names.appendAssumeCapacity(try self.gpa.dupe(u8, version_name));
        const from = try std.fs.path.join(self.gpa, &.{ folder, staging_name, "oretty" });
        defer self.gpa.free(from);
        try swap(self.gpa, io, folder, from, old_prefix ++ suffix, names.items);
    }
};

fn extract(io: Io, dest: Dir, archive: []const u8) !void {
    if (!windows) {
        var input: Io.Reader = .fixed(archive);
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var gzip: std.compress.flate.Decompress = .init(&input, .gzip, &window);
        return std.tar.extract(io, dest, &gzip.reader, .{});
    }
    try dest.writeFile(io, .{ .sub_path = "archive.zip", .data = archive });
    const file = try dest.openFile(io, "archive.zip", .{});
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(io, &buf);
    try std.zip.extract(dest, &reader, .{});
}

/// `names` を `fresh` から `folder` へ移す。前からあるものは `folder` の `old_name` によける。
/// 失敗したら元に戻す。`names` にないファイルには触らない
fn swap(gpa: Allocator, io: Io, folder: []const u8, fresh: []const u8, old_name: []const u8, names: []const []const u8) !void {
    const old = try std.fs.path.join(gpa, &.{ folder, old_name });
    defer gpa.free(old);
    try Dir.cwd().createDir(io, old, .default_dir);
    var moved: usize = 0;
    errdefer {
        while (moved > 0) {
            moved -= 1;
            move(gpa, io, folder, fresh, names[moved]) catch {};
            move(gpa, io, old, folder, names[moved]) catch {};
        }
        Dir.cwd().deleteDir(io, old) catch {};
    }
    for (names) |name| {
        var kept = true;
        move(gpa, io, folder, old, name) catch |err| switch (err) {
            error.FileNotFound => kept = false,
            else => return err,
        };
        move(gpa, io, fresh, folder, name) catch |err| {
            if (kept) move(gpa, io, old, folder, name) catch {};
            return err;
        };
        moved += 1;
    }
}

/// 標準の rename は、Windows では動いている実行ファイルに使えない（FileBusy になる）
fn move(gpa: Allocator, io: Io, from: []const u8, to: []const u8, name: []const u8) !void {
    const a = try std.fs.path.join(gpa, &.{ from, name });
    defer gpa.free(a);
    const b = try std.fs.path.join(gpa, &.{ to, name });
    defer gpa.free(b);
    if (!windows) return Dir.cwd().rename(a, Dir.cwd(), b, io);
    const wide_a = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, a);
    defer gpa.free(wide_a);
    const wide_b = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, b);
    defer gpa.free(wide_b);
    if (MoveFileExW(wide_a, wide_b, 0).toBool()) return;
    return switch (std.os.windows.GetLastError()) {
        .FILE_NOT_FOUND, .PATH_NOT_FOUND => error.FileNotFound,
        .ACCESS_DENIED => error.AccessDenied,
        .SHARING_VIOLATION => error.FileBusy,
        else => error.MoveFailed,
    };
}

extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: [*:0]const u16, flags: u32) callconv(.winapi) std.os.windows.BOOL;

/// 画面にそのまま出すので、変なものは受けない
fn validVersion(text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, "oretty ") or text.len > 100) return false;
    for (text) |c| if (c < 0x20 or c >= 0x7F) return false;
    return true;
}

/// `sha256sum` の出力から探す
fn findSum(text: []const u8, name: []const u8) ?[32]u8 {
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (line.len < 66 or !std.mem.eql(u8, line[66..], name)) continue;
        var out: [32]u8 = undefined;
        const bytes = std.fmt.hexToBytes(&out, line[0..64]) catch return null;
        return if (bytes.len == 32) out else null;
    }
    return null;
}

pub fn errorText(err: anyerror) []const u8 {
    return switch (err) {
        error.UnexpectedAnswer => "配布元の内容が想定と違います。少し待ってから試してください",
        error.ChecksumMismatch => "ハッシュが合いません。少し待ってから試してください",
        error.NewVersionDoesNotRun => "新しい版をこの環境で動かせません",
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => "oretty のあるフォルダに書き込めません",
        error.UnknownHostName, error.NameServerFailure, error.NetworkUnreachable, error.ConnectionRefused => "配布元につながりません",
        error.TlsInitializationFailed, error.CertificateBundleLoadFailure => "配布元と安全な通信を始められません",
        error.ReadFailed, error.WriteFailed, error.HttpConnectionClosing => "通信が途中で切れました",
        else => @errorName(err),
    };
}

const testing = std.testing;

test "ハッシュの一覧と版の読み取り" {
    const a: [64]u8 = @splat('a');
    const one: [64]u8 = @splat('1');
    const bad: [64]u8 = @splat('z');
    const text = a ++ "  a.zip\r\n" ++ one ++ "  b.zip\nshort  c.zip\n" ++ bad ++ "  d.zip\n";
    try testing.expectEqual(0xAA, findSum(text, "a.zip").?[0]);
    try testing.expectEqual(0x11, findSum(text, "b.zip").?[31]);
    for ([_][]const u8{ "c.zip", "d.zip", "zip", "" }) |name| try testing.expectEqual(null, findSum(text, name));
    try testing.expect(validVersion("oretty 0.2.0 (f24ea29) 2026-12-29 06:30 UTC"));
    try testing.expect(!validVersion("<!DOCTYPE html>"));
    try testing.expect(!validVersion("oretty \x1b[31m"));
}

const Fixture = struct {
    tmp: testing.TmpDir,

    fn init() !Fixture {
        const self: Fixture = .{ .tmp = testing.tmpDir(.{ .iterate = true }) };
        for ([_][]const u8{ "in/licenses", "new/licenses" }) |path| try self.tmp.dir.createDirPath(testing.io, path);
        for ([_][2][]const u8{
            .{ "in/oretty", "1" },  .{ "in/licenses/a", "1" },  .{ "in/mine", "my" },
            .{ "new/oretty", "2" }, .{ "new/licenses/b", "2" }, .{ "new/added", "2" },
        }) |f| try self.tmp.dir.writeFile(testing.io, .{ .sub_path = f[0], .data = f[1] });
        return self;
    }

    fn call(self: *Fixture, names: []const []const u8) !void {
        var in: [128]u8 = undefined;
        var new: [128]u8 = undefined;
        return swap(
            testing.allocator,
            testing.io,
            try std.fmt.bufPrint(&in, ".zig-cache/tmp/{s}/in", .{&self.tmp.sub_path}),
            try std.fmt.bufPrint(&new, ".zig-cache/tmp/{s}/new", .{&self.tmp.sub_path}),
            old_prefix ++ "x",
            names,
        );
    }

    /// null ならファイルがないこと
    fn expect(self: *Fixture, path: []const u8, expected: ?[]const u8) !void {
        errdefer std.debug.print("{s}\n", .{path});
        var buf: [16]u8 = undefined;
        const got = self.tmp.dir.readFile(testing.io, path, &buf) catch |err| {
            try testing.expectEqual(error.FileNotFound, err);
            return testing.expect(expected == null);
        };
        try testing.expectEqualStrings(expected orelse return error.TestUnexpectedResult, got);
    }
};

test "入れ替えて、古いものは次に消す" {
    var f: Fixture = try .init();
    defer f.tmp.cleanup();
    try f.call(&.{ "oretty", "licenses", "added" });
    try f.expect("in/oretty", "2");
    try f.expect("in/licenses/a", null);
    try f.expect("in/licenses/b", "2");
    try f.expect("in/added", "2");
    try f.expect("in/mine", "my");
    try f.expect("in/.oretty-old-x/oretty", "1");
    var buf: [128]u8 = undefined;
    cleanUp(testing.io, try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/in", .{&f.tmp.sub_path}));
    try f.expect("in/.oretty-old-x/oretty", null);
    try f.expect("in/oretty", "2");
}

test "途中で失敗したら元に戻す" {
    var f: Fixture = try .init();
    defer f.tmp.cleanup();
    try testing.expectError(error.FileNotFound, f.call(&.{ "oretty", "added", "licenses", "missing" }));
    try f.expect("in/oretty", "1");
    try f.expect("in/licenses/a", "1");
    try f.expect("in/licenses/b", null);
    try f.expect("in/added", null);
    try f.expect("new/oretty", "2");
    try testing.expectError(error.FileNotFound, f.tmp.dir.access(testing.io, "in/.oretty-old-x", .{}));
    // 前からあるものだけが動いた後
    try testing.expectError(error.FileNotFound, f.call(&.{"mine"}));
    try f.expect("in/mine", "my");
}
