//! シェルを擬似端末で動かす。
//!
//! 待つ処理は3つのスレッドに分ける。出力を読む、入力を書く、子の終了を待つ。
//! これらのスレッドは、ここの待ち行列のほかには触らない。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const command_mod = @import("command.zig");
pub const Command = command_mod.Command;
pub const environment = command_mod.environment;

const Backend = switch (builtin.os.tag) {
    .windows => @import("conpty.zig").Backend,
    .linux => @import("posix.zig").Backend,
    else => @compileError("対応していない OS"),
};

/// Windows で、`dir` に同梱した ConPTY を使う。使えなければ false で、OS 標準のものになる。
/// 最初の `Pty.start` より先に呼ぶ
pub fn useBundledConpty(gpa: Allocator, io: Io, dir: []const u8) bool {
    if (builtin.os.tag != .windows) return true;
    return @import("conpty.zig").useBundled(gpa, io, dir);
}

/// 曖昧幅を2にしても、擬似端末と幅がずれないか。`useBundledConpty` の後に呼ぶ
pub fn supportsAmbiguousWide() bool {
    if (builtin.os.tag != .windows) return true;
    return @import("conpty.zig").supportsAmbiguousWide();
}

pub const Size = struct {
    cols: u16,
    rows: u16,
    /// 1セルの画素数。分からなければ 0
    cell_width: u16 = 0,
    cell_height: u16 = 0,
};

pub const Spec = struct {
    command: *const Command,
    env: *const std.process.Environ.Map,
    /// null なら自分と同じ
    cwd: ?[]const u8 = null,
    size: Size,
    /// 曖昧幅の文字を2セルと数えさせる。効くのは `supportsAmbiguousWide` のときだけ
    ambiguous_wide: bool = false,
};

pub const StartError = error{
    OutOfMemory,
    /// OS が擬似端末やスレッドを作れない
    PtyUnavailable,
    /// コマンドを起動できない
    SpawnFailed,
};

/// 読めるものができたことを知らせる。別スレッドから呼ばれる
pub const Wake = struct {
    context: ?*anyopaque = null,
    func: *const fn (context: ?*anyopaque) void,
};

pub const Pty = struct {
    gpa: Allocator,
    io: Io,
    backend: Backend,
    wake: Wake,

    mutex: Io.Mutex = .init,
    closing: bool = false,

    /// 出力の待ち行列（環状）。いっぱいなら読み取りを止め、シェルを待たせる
    ring: []u8,
    ring_start: usize = 0,
    ring_len: usize = 0,
    ring_space: Io.Condition = .init,
    /// 読み取りスレッドが受け取った量と、待ち行列が空くのを待っているか
    received: u64 = 0,
    pushing: bool = false,

    /// まだ書いていない入力
    input: std.ArrayList(u8) = .empty,
    input_ready: Io.Condition = .init,
    input_broken: bool = false,

    exit_code: ?u32 = null,
    exited: Io.Event = .unset,
    output_ended: Io.Event = .unset,
    input_ended: Io.Event = .unset,
    /// 子が終わり、残りの出力も受け取った。以降の出力は捨てる
    settled: bool = false,

    reader: std.Thread = undefined,
    writer: std.Thread = undefined,
    waiter: std.Thread = undefined,

    const ring_size = 256 * 1024;
    /// 相手が読まないまま、際限なくためない
    const max_input = 64 * 1024 * 1024;
    /// 子が終わった後に受け取る量。OS がためている分より多く、裏のプロセスの出力は待ち続けない
    const max_tail = 1024 * 1024;
    /// 終わるように伝えてから、強制終了するまで
    const grace_ms = 500;

    pub fn start(gpa: Allocator, io: Io, spec: Spec, wake: Wake) StartError!*Pty {
        const self = try gpa.create(Pty);
        errdefer gpa.destroy(self);
        const ring = try gpa.alloc(u8, ring_size);
        errdefer gpa.free(ring);
        self.* = .{ .gpa = gpa, .io = io, .wake = wake, .ring = ring, .backend = try .start(gpa, io, spec) };

        // 途中で失敗したら、動き始めたスレッドだけを止める
        self.reader = std.Thread.spawn(.{}, readLoop, .{self}) catch {
            self.backend.kill();
            _ = self.backend.wait();
            self.backend.deinit();
            return error.PtyUnavailable;
        };
        self.waiter = std.Thread.spawn(.{}, waitLoop, .{self}) catch {
            self.beginClose();
            self.backend.kill();
            _ = self.backend.wait();
            self.join(self.reader, &self.output_ended);
            self.backend.deinit();
            return error.PtyUnavailable;
        };
        self.writer = std.Thread.spawn(.{}, writeLoop, .{self}) catch {
            self.beginClose();
            self.finish();
            self.backend.deinit();
            return error.PtyUnavailable;
        };
        return self;
    }

    /// シェルを終わらせて片付ける。長くても grace_ms ほどで戻る
    pub fn destroy(self: *Pty) void {
        self.beginClose();
        self.finish();
        self.join(self.writer, &self.input_ended);
        self.backend.deinit();
        self.input.deinit(self.gpa);
        self.gpa.free(self.ring);
        self.gpa.destroy(self);
    }

    /// 終わるよう伝えるだけで、待たない。後で必ず destroy を呼ぶこと
    pub fn beginClose(self: *Pty) void {
        self.mutex.lockUncancelable(self.io);
        self.closing = true; // 以降の出力は捨てる
        self.ring_space.broadcast(self.io);
        self.input_ready.broadcast(self.io);
        self.mutex.unlock(self.io);
        self.backend.beginClose();
    }

    fn finish(self: *Pty) void {
        self.exited.waitTimeout(self.io, milliseconds(grace_ms)) catch self.backend.kill();
        // 孫のプロセスが残っていると、出力が閉じないことがある
        self.join(self.reader, &self.output_ended);
        self.waiter.join();
    }

    fn join(self: *Pty, thread: std.Thread, ended: *Io.Event) void {
        while (true) {
            ended.waitTimeout(self.io, milliseconds(20)) catch {
                self.backend.interrupt(thread);
                continue;
            };
            break;
        }
        thread.join();
    }

    fn milliseconds(n: i64) Io.Timeout {
        return .{ .duration = .{ .raw = .fromMilliseconds(n), .clock = .awake } };
    }

    /// たまっている出力を写す。待たない
    pub fn read(self: *Pty, buf: []u8) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const n = @min(buf.len, self.ring_len);
        const first = @min(n, self.ring.len - self.ring_start);
        @memcpy(buf[0..first], self.ring[self.ring_start..][0..first]);
        @memcpy(buf[first..n], self.ring[0 .. n - first]);
        self.ring_start = (self.ring_start + n) % self.ring.len;
        self.ring_len -= n;
        if (n > 0) self.ring_space.signal(self.io);
        return n;
    }

    /// 入力を送る。待たない
    pub fn write(self: *Pty, bytes: []const u8) error{ OutOfMemory, InputClosed, InputFull }!void {
        if (bytes.len == 0) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.input_broken) return error.InputClosed;
        if (self.input.items.len + bytes.len > max_input) return error.InputFull;
        try self.input.appendSlice(self.gpa, bytes);
        self.input_ready.signal(self.io);
    }

    pub fn resize(self: *Pty, size: Size) void {
        self.backend.resize(size);
    }

    /// シェルが終わり、出力もすべて読み終えたら、終了コードを返す
    pub fn finished(self: *Pty) ?u32 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return if (self.settled and self.ring_len == 0) self.exit_code else null;
    }

    // ---- 別スレッド ----

    fn readLoop(self: *Pty) void {
        var buf: [32 * 1024]u8 = undefined;
        while (true) {
            const n = self.backend.read(&buf);
            if (n == 0) break;
            self.push(buf[0..n]);
        }
        self.output_ended.set(self.io);
    }

    fn push(self: *Pty, bytes: []const u8) void {
        var rest = bytes;
        while (rest.len > 0) {
            self.mutex.lockUncancelable(self.io);
            self.pushing = true;
            while (self.ring_len == self.ring.len and !self.closing and !self.settled) {
                self.ring_space.waitUncancelable(self.io, &self.mutex);
            }
            if (self.closing or self.settled) return self.mutex.unlock(self.io);
            const was_empty = self.ring_len == 0;
            const end = (self.ring_start + self.ring_len) % self.ring.len;
            const n = @min(rest.len, self.ring.len - self.ring_len, self.ring.len - end);
            @memcpy(self.ring[end..][0..n], rest[0..n]);
            self.ring_len += n;
            rest = rest[n..];
            self.received += n;
            self.pushing = rest.len > 0;
            self.mutex.unlock(self.io);
            // 読み残しがある間は、読む側が続きを読みに来る
            if (was_empty) self.wake.func(self.wake.context);
        }
    }

    fn writeLoop(self: *Pty) void {
        defer self.input_ended.set(self.io);
        var taken: std.ArrayList(u8) = .empty;
        defer taken.deinit(self.gpa);
        while (true) {
            self.mutex.lockUncancelable(self.io);
            while (self.input.items.len == 0 and !self.closing) self.input_ready.waitUncancelable(self.io, &self.mutex);
            if (self.closing) return self.mutex.unlock(self.io);
            std.mem.swap(std.ArrayList(u8), &taken, &self.input);
            self.mutex.unlock(self.io);

            const written = self.backend.write(taken.items);
            // 大きな貼り付けの後に、メモリを持ち続けない
            if (taken.capacity > 64 * 1024) taken.clearAndFree(self.gpa) else taken.clearRetainingCapacity();
            if (!written) {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                self.input_broken = true;
                return;
            }
        }
    }

    /// 残りの出力を受け取り終えるまで待つ。出力が閉じるか、しばらく何も届かなければ終わりとみなす
    fn drain(self: *Pty) void {
        self.mutex.lockUncancelable(self.io);
        const begin = self.received;
        self.mutex.unlock(self.io);
        var last = begin;
        while (true) {
            if (self.output_ended.waitTimeout(self.io, milliseconds(Backend.drain_ms))) return else |_| {}
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            // 画面の側が読むのを待っている間は、届かなくても終わりではない
            const idle = !self.pushing and self.received == last;
            if (self.closing or idle or self.received - begin > max_tail) return;
            last = self.received;
        }
    }

    fn waitLoop(self: *Pty) void {
        const code = self.backend.wait();
        self.exited.set(self.io);
        self.backend.afterExit();
        self.drain();
        self.mutex.lockUncancelable(self.io);
        self.exit_code = code;
        self.settled = true;
        self.ring_space.broadcast(self.io);
        self.mutex.unlock(self.io);
        self.wake.func(self.wake.context);
    }
};
