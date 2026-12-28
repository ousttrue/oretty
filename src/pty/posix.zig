//! Linux の擬似端末。
//!
//! 読み書きは別スレッドから呼ぶ。閉じるときは stop を立てて、待っているスレッドを起こす。

const std = @import("std");
const linux = std.os.linux;
const pty = @import("pty.zig");

pub const Backend = struct {
    master: linux.fd_t,
    /// eventfd。立てたら戻さない
    stop: linux.fd_t,
    pid: linux.pid_t,
    io: std.Io,
    /// 回収した後の pid に信号を送らないための鍵
    mutex: std.Io.Mutex = .init,
    reaped: bool = false,

    /// 子が終わった後、残りの出力を待つ時間。裏で動くプロセスが端末を持ち続けることがある
    pub const drain_ms = 300;

    pub fn start(gpa: std.mem.Allocator, io: std.Io, spec: pty.Spec) pty.StartError!Backend {
        const env = try spec.env.createPosixBlock(gpa, .{});
        defer env.deinit(gpa);
        const cwd: ?[:0]const u8 = if (spec.cwd) |dir| try gpa.dupeSentinel(u8, dir, 0) else null;
        defer if (cwd) |dir| gpa.free(dir);

        const master = try fd(linux.open("/dev/ptmx", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true, .NONBLOCK = true }, 0));
        errdefer close(master);
        var unlock: c_int = 0;
        try ok(linux.ioctl(master, linux.T.IOCSPTLCK, @intFromPtr(&unlock)));
        const flags: linux.O = .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true };
        const slave = try fd(linux.ioctl(master, linux.T.IOCGPTPEER, @as(u32, @bitCast(flags))));
        defer close(slave);

        var termios: linux.termios = undefined;
        if (linux.errno(linux.tcgetattr(slave, &termios)) == .SUCCESS) {
            termios.iflag.IUTF8 = true; // 行編集で、1文字を1文字として消す
            _ = linux.tcsetattr(slave, .NOW, &termios);
        }
        setSize(master, spec.size);

        const stop = try fd(linux.eventfd(0, linux.EFD.CLOEXEC));
        errdefer close(stop);
        // exec に失敗したら、子がここへ errno を書く。成功すれば何も書かれずに閉じる
        var report: [2]linux.fd_t = undefined;
        try ok(linux.pipe2(&report, .{ .CLOEXEC = true }));
        defer close(report[0]);

        const forked = linux.fork();
        if (linux.errno(forked) != .SUCCESS) {
            close(report[1]);
            return error.PtyUnavailable;
        }
        if (forked == 0) child(slave, report[1], cwd, spec.command, env.slice.ptr);
        close(report[1]);
        const pid: linux.pid_t = @intCast(forked);

        var failure: u32 = 0;
        while (true) {
            const n = linux.read(report[0], std.mem.asBytes(&failure), @sizeOf(u32));
            if (linux.errno(n) == .INTR) continue;
            if (linux.errno(n) != .SUCCESS or n == 0) break;
            var status: i32 = 0;
            while (linux.errno(linux.wait4(pid, &status, 0, null)) == .INTR) {}
            return error.SpawnFailed;
        }
        return .{ .master = master, .stop = stop, .pid = pid, .io = io };
    }

    /// fork した子の側。ほかのスレッドの状態は分からないので、システムコールだけを使う
    fn child(slave: linux.fd_t, report: linux.fd_t, cwd: ?[:0]const u8, command: *const pty.Command, env: [*:null]const ?[*:0]const u8) noreturn {
        const failure = blk: {
            // 無視している信号は exec の後も引き継がれるので、既定に戻す
            const default: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.DFL }, .mask = linux.sigemptyset(), .flags = 0 };
            for ([_]linux.SIG{ .HUP, .INT, .QUIT, .PIPE, .ALRM, .TERM, .CHLD, .TSTP, .TTIN, .TTOU, .USR1, .USR2 }) |sig| {
                _ = linux.sigaction(sig, &default, null);
            }
            const none = linux.sigemptyset();
            _ = linux.sigprocmask(linux.SIG.SETMASK, &none, null);

            var e = linux.errno(linux.setsid());
            if (e != .SUCCESS) break :blk e;
            e = linux.errno(linux.ioctl(slave, linux.T.IOCSCTTY, 0));
            if (e != .SUCCESS) break :blk e;
            for (0..3) |i| {
                e = linux.errno(linux.dup2(slave, @intCast(i)));
                if (e != .SUCCESS) break :blk e;
            }
            if (cwd) |dir| {
                e = linux.errno(linux.chdir(dir));
                if (e != .SUCCESS) break :blk e;
            }
            // GPU や Wayland などの fd をシェルに渡さない
            _ = linux.close_range(3, std.math.maxInt(linux.fd_t), .{ .UNSHARE = false, .CLOEXEC = true });
            break :blk linux.errno(linux.execve(command.path, command.argv.ptr, env));
        };
        const code: u32 = @backingInt(failure);
        _ = linux.write(report, std.mem.asBytes(&code), @sizeOf(u32));
        linux.exit_group(127);
    }

    /// 0 は終わり
    pub fn read(self: *Backend, buf: []u8) usize {
        while (self.ready(linux.POLL.IN)) {
            const n = linux.read(self.master, buf.ptr, buf.len);
            switch (linux.errno(n)) {
                .SUCCESS => return n,
                .INTR, .AGAIN => {},
                else => return 0, // 端末を開いているプロセスがいなくなると EIO
            }
        }
        return 0;
    }

    /// false なら、もう書けない
    pub fn write(self: *Backend, bytes: []const u8) bool {
        var rest = bytes;
        while (rest.len > 0) {
            if (!self.ready(linux.POLL.OUT)) return false;
            const n = linux.write(self.master, rest.ptr, rest.len);
            switch (linux.errno(n)) {
                .SUCCESS => rest = rest[n..],
                .INTR, .AGAIN => {},
                else => return false,
            }
        }
        return true;
    }

    /// 読み書きできるまで待つ。閉じ始めたら false
    fn ready(self: *Backend, events: i16) bool {
        var fds = [_]linux.pollfd{
            .{ .fd = self.master, .events = events, .revents = 0 },
            .{ .fd = self.stop, .events = linux.POLL.IN, .revents = 0 },
        };
        while (true) {
            switch (linux.errno(linux.poll(&fds, fds.len, -1))) {
                .SUCCESS => return fds[1].revents == 0,
                .INTR => {},
                else => return false,
            }
        }
    }

    pub fn resize(self: *Backend, size: pty.Size) void {
        setSize(self.master, size);
    }

    fn setSize(master: linux.fd_t, size: pty.Size) void {
        const ws: std.posix.winsize = .{
            .row = size.rows,
            .col = size.cols,
            .xpixel = size.cols *| size.cell_width,
            .ypixel = size.rows *| size.cell_height,
        };
        _ = linux.ioctl(master, linux.T.IOCSWINSZ, @intFromPtr(&ws));
    }

    /// 子が終わるまで待つ。信号で終わったら 128 + 番号
    pub fn wait(self: *Backend) u32 {
        // まず回収せずに待つ。回収は、信号を送る側と鍵で分ける
        var info: linux.siginfo_t = undefined;
        while (linux.errno(linux.waitid(.PID, self.pid, &info, linux.W.EXITED | linux.W.NOWAIT, null)) == .INTR) {}
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var status: i32 = 0;
        while (linux.errno(linux.wait4(self.pid, &status, 0, null)) == .INTR) {}
        self.reaped = true;
        const s: u32 = @bitCast(status);
        return if (linux.W.IFEXITED(s)) linux.W.EXITSTATUS(s) else 128 + (s & 0x7F);
    }

    pub fn afterExit(_: *Backend) void {}

    /// 読み書きをやめさせ、子に終わるよう伝える
    pub fn beginClose(self: *Backend) void {
        const one: u64 = 1;
        _ = linux.write(self.stop, std.mem.asBytes(&one), 8);
        self.signal(.HUP);
    }

    pub fn kill(self: *Backend) void {
        self.signal(.KILL);
    }

    fn signal(self: *Backend, sig: linux.SIG) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        // 子は setsid しているので、pid はプロセスグループの番号でもある
        if (!self.reaped) _ = linux.kill(-self.pid, sig);
    }

    /// beginClose の後は、どのスレッドも待たずに戻る
    pub fn interrupt(_: *Backend, _: std.Thread) void {}

    /// すべてのスレッドが終わってから呼ぶ。残ったプロセスには、カーネルが SIGHUP を送る
    pub fn deinit(self: *Backend) void {
        close(self.master);
        close(self.stop);
    }

    fn ok(result: usize) error{PtyUnavailable}!void {
        if (linux.errno(result) != .SUCCESS) return error.PtyUnavailable;
    }

    fn fd(result: usize) error{PtyUnavailable}!linux.fd_t {
        try ok(result);
        return @intCast(result);
    }

    fn close(handle: linux.fd_t) void {
        _ = linux.close(handle);
    }
};
