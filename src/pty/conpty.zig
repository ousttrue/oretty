//! Windows の擬似コンソール（ConPTY）。
//!
//! 同梱の conpty.dll を使う。OS 標準のものは Kitty 画像のデータを捨てる（CLAUDE.md の9章）。
//! 見つからなければ OS 標準で動く。

const std = @import("std");
const windows = std.os.windows;
const pty = @import("pty.zig");
const HANDLE = windows.HANDLE;
const DWORD = windows.DWORD;
const BOOL = windows.BOOL;
const HRESULT = i32;
const HPCON = *anyopaque;

const Api = struct {
    create: *const fn (windows.COORD, HANDLE, HANDLE, DWORD, *?HPCON) callconv(.winapi) HRESULT,
    resize: *const fn (HPCON, windows.COORD) callconv(.winapi) HRESULT,
    close: *const fn (HPCON) callconv(.winapi) void,
    flags: DWORD = 0,

    const system: Api = .{ .create = CreatePseudoConsole, .resize = ResizePseudoConsole, .close = ClosePseudoConsole };
};

/// 最初のシェルを起動する前に決める
var active: Api = .system;

/// `dir`（絶対パス）にある conpty.dll と OpenConsole.exe を使う。使えなければ false で、OS 標準のまま
pub fn useBundled(gpa: std.mem.Allocator, io: std.Io, dir: []const u8) bool {
    return tryBundled(gpa, io, dir) catch false;
}

fn tryBundled(gpa: std.mem.Allocator, io: std.Io, dir: []const u8) !bool {
    if (!std.fs.path.isAbsolute(dir)) return false;
    // OpenConsole.exe がないと、conpty.dll は黙って OS 標準に切り替える。先に確かめて知らせられるようにする
    const host = try std.fs.path.join(gpa, &.{ dir, "OpenConsole.exe" });
    defer gpa.free(host);
    std.Io.Dir.cwd().access(io, host, .{}) catch return false;
    const path = try std.fs.path.join(gpa, &.{ dir, "conpty.dll" });
    defer gpa.free(path);
    const path_w = try std.unicode.wtf8ToWtf16LeAllocZ(gpa, path);
    defer gpa.free(path_w);
    const module = LoadLibraryExW(path_w, null, load_library_search_system32) orelse return false;
    active = .{
        .create = @ptrCast(GetProcAddress(module, "ConptyCreatePseudoConsole") orelse return false),
        .resize = @ptrCast(GetProcAddress(module, "ConptyResizePseudoConsole") orelse return false),
        .close = @ptrCast(GetProcAddress(module, "ConptyClosePseudoConsole") orelse return false),
        .flags = glyph_width_wcswidth,
    };
    return true;
}

/// 絶対パスで指定した DLL が使うものは、System32 からだけ探す
const load_library_search_system32 = 0x800;
/// 幅を1文字ずつ決める。width.zig と同じ考え方
const glyph_width_wcswidth = 0x10;
const ambiguous_is_wide = 0x20;

/// OS 標準のものは、曖昧幅の指定を知らない
pub fn supportsAmbiguousWide() bool {
    return active.flags != 0;
}

const StartupInfoEx = extern struct {
    info: windows.STARTUPINFOW,
    attributes: ?*anyopaque,
};

const attribute_pseudoconsole = 0x00020016;
const create_unicode_environment = 0x00000400;
const extended_startupinfo_present = 0x00080000;
const infinite = 0xFFFFFFFF;

pub const Backend = struct {
    api: Api,
    io: std.Io,
    /// console を閉じる側と、大きさを変える側を分ける鍵
    mutex: std.Io.Mutex = .init,
    console: ?HPCON,
    input: HANDLE,
    output: HANDLE,
    process: HANDLE,

    /// 擬似コンソールを閉じると出力は必ず終わるので、長めに待つ
    pub const drain_ms = 5000;

    pub fn start(gpa: std.mem.Allocator, io: std.Io, spec: pty.Spec) pty.StartError!Backend {
        const path = try wide(gpa, spec.command.path);
        defer gpa.free(path);
        const line = try wide(gpa, spec.command.line);
        defer gpa.free(line);
        const cwd: ?[:0]u16 = if (spec.cwd) |dir| try wide(gpa, dir) else null;
        defer if (cwd) |dir| gpa.free(dir);
        const env = spec.env.createWindowsBlock(gpa, .{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidWtf8 => return error.SpawnFailed,
        };
        defer env.deinit(gpa);

        const api = active;
        var console_in: HANDLE = undefined;
        var input: HANDLE = undefined;
        if (!CreatePipe(&console_in, &input, null, pipe_size).toBool()) return error.PtyUnavailable;
        errdefer windows.CloseHandle(input);
        defer windows.CloseHandle(console_in); // 擬似コンソールが写しを持つ
        var output: HANDLE = undefined;
        var console_out: HANDLE = undefined;
        if (!CreatePipe(&output, &console_out, null, pipe_size).toBool()) return error.PtyUnavailable;
        var output_open = true;
        errdefer if (output_open) windows.CloseHandle(output);
        defer windows.CloseHandle(console_out);

        const flags = if (spec.ambiguous_wide and api.flags != 0) api.flags | ambiguous_is_wide else api.flags;
        var created: ?HPCON = null;
        if (api.create(coord(spec.size), console_in, console_out, flags, &created) < 0) return error.PtyUnavailable;
        const console = created orelse return error.PtyUnavailable;
        // 失敗したときは読む相手がいないので、先に出力を閉じて、待たされないようにする
        errdefer {
            windows.CloseHandle(output);
            output_open = false;
            api.close(console);
        }

        var size: usize = 0;
        _ = InitializeProcThreadAttributeList(null, 1, 0, &size);
        const attributes = try gpa.alignedAlloc(u8, .of(usize), size);
        defer gpa.free(attributes);
        if (!InitializeProcThreadAttributeList(attributes.ptr, 1, 0, &size).toBool()) return error.PtyUnavailable;
        defer DeleteProcThreadAttributeList(attributes.ptr);
        if (!UpdateProcThreadAttribute(attributes.ptr, 0, attribute_pseudoconsole, console, @sizeOf(HPCON), null, null).toBool()) {
            return error.PtyUnavailable;
        }

        var startup: StartupInfoEx = .{ .info = std.mem.zeroes(windows.STARTUPINFOW), .attributes = attributes.ptr };
        startup.info.cb = @sizeOf(StartupInfoEx);
        // 標準入出力を空と明示する。そうしないと、自分の標準出力が渡ることがある
        startup.info.dwFlags = windows.STARTF_USESTDHANDLES;
        // 「Ctrl+C を無視する」設定は子に引き継がれ、シェルの中でも止められなくなる
        _ = SetConsoleCtrlHandler(null, .FALSE);
        var process: windows.PROCESS.INFORMATION = undefined;
        if (!CreateProcessW(
            path,
            line,
            null,
            null,
            .FALSE,
            create_unicode_environment | extended_startupinfo_present,
            env.slice.ptr,
            if (cwd) |dir| dir.ptr else null,
            &startup.info,
            &process,
        ).toBool()) return error.SpawnFailed;
        windows.CloseHandle(process.hThread);
        return .{ .api = api, .io = io, .console = console, .input = input, .output = output, .process = process.hProcess };
    }

    const pipe_size = 64 * 1024;

    fn wide(gpa: std.mem.Allocator, text: []const u8) pty.StartError![:0]u16 {
        if (std.mem.indexOfScalar(u8, text, 0) != null) return error.SpawnFailed;
        return std.unicode.wtf8ToWtf16LeAllocZ(gpa, text) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidWtf8 => error.SpawnFailed,
        };
    }

    fn coord(size: pty.Size) windows.COORD {
        const max = std.math.maxInt(i16);
        return .{ .X = @intCast(@min(size.cols, max)), .Y = @intCast(@min(size.rows, max)) };
    }

    /// 0 は終わり
    pub fn read(self: *Backend, buf: []u8) usize {
        while (true) {
            var n: DWORD = 0;
            if (!ReadFile(self.output, buf.ptr, @intCast(buf.len), &n, null).toBool()) return 0;
            if (n > 0) return n;
        }
    }

    /// false なら、もう書けない
    pub fn write(self: *Backend, bytes: []const u8) bool {
        var rest = bytes;
        while (rest.len > 0) {
            var n: DWORD = 0;
            if (!WriteFile(self.input, rest.ptr, @intCast(@min(rest.len, pipe_size)), &n, null).toBool()) return false;
            rest = rest[n..];
        }
        return true;
    }

    pub fn resize(self: *Backend, size: pty.Size) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.console) |console| _ = self.api.resize(console, coord(size));
    }

    /// 子が終わるまで待つ
    pub fn wait(self: *Backend) u32 {
        _ = WaitForSingleObject(self.process, infinite);
        var code: DWORD = 0;
        _ = GetExitCodeProcess(self.process, &code);
        return code;
    }

    /// 子が終わっても擬似コンソールは残り、出力が閉じない。閉じて、残りを出させる
    pub fn afterExit(self: *Backend) void {
        self.closeConsole();
    }

    /// 出力を読み続けている間に呼ぶこと。読まないと、古い版では戻ってこない
    pub fn beginClose(self: *Backend) void {
        self.closeConsole();
    }

    fn closeConsole(self: *Backend) void {
        self.mutex.lockUncancelable(self.io);
        const taken = self.console;
        self.console = null;
        self.mutex.unlock(self.io);
        if (taken) |console| self.api.close(console);
    }

    pub fn kill(self: *Backend) void {
        _ = TerminateProcess(self.process, 1);
    }

    /// 読み書きで待っているスレッドを戻す。待つ直前だと空振りするので、終わるまで繰り返し呼ぶこと
    pub fn interrupt(_: *Backend, thread: std.Thread) void {
        _ = CancelSynchronousIo(thread.getHandle());
    }

    /// すべてのスレッドが終わってから呼ぶ
    pub fn deinit(self: *Backend) void {
        self.closeConsole();
        windows.CloseHandle(self.input);
        windows.CloseHandle(self.output);
        windows.CloseHandle(self.process);
    }
};

extern "kernel32" fn CreatePseudoConsole(size: windows.COORD, input: HANDLE, output: HANDLE, flags: DWORD, console: *?HPCON) callconv(.winapi) HRESULT;
extern "kernel32" fn ResizePseudoConsole(console: HPCON, size: windows.COORD) callconv(.winapi) HRESULT;
extern "kernel32" fn ClosePseudoConsole(console: HPCON) callconv(.winapi) void;
extern "kernel32" fn LoadLibraryExW(path: [*:0]const u16, file: ?HANDLE, flags: DWORD) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
extern "kernel32" fn CreatePipe(read: *HANDLE, write: *HANDLE, security: ?*windows.SECURITY_ATTRIBUTES, size: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn ReadFile(file: HANDLE, buffer: [*]u8, len: DWORD, read: *DWORD, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WriteFile(file: HANDLE, buffer: [*]const u8, len: DWORD, written: *DWORD, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(handle: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn GetExitCodeProcess(process: HANDLE, code: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn TerminateProcess(process: HANDLE, code: u32) callconv(.winapi) BOOL;
extern "kernel32" fn CancelSynchronousIo(thread: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleCtrlHandler(handler: ?*const anyopaque, add: BOOL) callconv(.winapi) BOOL;
extern "kernel32" fn InitializeProcThreadAttributeList(list: ?*anyopaque, count: DWORD, flags: DWORD, size: *usize) callconv(.winapi) BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(list: *anyopaque, flags: DWORD, attribute: usize, value: *anyopaque, size: usize, previous: ?*anyopaque, return_size: ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteProcThreadAttributeList(list: *anyopaque) callconv(.winapi) void;
extern "kernel32" fn CreateProcessW(
    path: [*:0]const u16,
    line: [*:0]u16,
    process_security: ?*windows.SECURITY_ATTRIBUTES,
    thread_security: ?*windows.SECURITY_ATTRIBUTES,
    inherit: BOOL,
    flags: DWORD,
    env: ?[*]const u16,
    cwd: ?[*:0]const u16,
    startup: *windows.STARTUPINFOW,
    process: *windows.PROCESS.INFORMATION,
) callconv(.winapi) BOOL;
