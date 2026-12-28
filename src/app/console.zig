//! コマンドとして使われたときの出力。
//!
//! Windows の oretty.exe は画面を持つアプリなので、リダイレクトされていなければ出力先がない。
//! そのときは、起動元のコンソールにつないで書く。

const std = @import("std");
const builtin = @import("builtin");
const windows = std.os.windows;

pub const Stream = enum { out, err };

pub fn write(gpa: std.mem.Allocator, io: std.Io, stream: Stream, text: []const u8) !void {
    if (builtin.os.tag == .windows) return writeWindows(gpa, stream, text);
    const file: std.Io.File = if (stream == .out) .stdout() else .stderr();
    var buf: [4096]u8 = undefined;
    var writer = file.writer(io, &buf);
    try writer.interface.writeAll(text);
    try writer.interface.flush();
}

fn writeWindows(gpa: std.mem.Allocator, stream: Stream, text: []const u8) !void {
    const given = GetStdHandle(if (stream == .out) std_output else std_error);
    var mode: u32 = 0;
    if (given) |handle| if (handle != windows.INVALID_HANDLE_VALUE and GetFileType(handle) != file_type_unknown) {
        if (!GetConsoleMode(handle, &mode).toBool()) return writeFile(handle, text);
        return writeConsole(gpa, handle, text);
    };
    _ = AttachConsole(attach_parent); // すでにつないであれば失敗するが、それでよい
    const name = std.unicode.utf8ToUtf16LeStringLiteral("CONOUT$");
    const handle = CreateFileW(name, generic_read_write, share_read_write, null, open_existing, 0, null);
    if (handle == windows.INVALID_HANDLE_VALUE) return error.NoConsole;
    defer windows.CloseHandle(handle);
    try writeConsole(gpa, handle, text);
}

fn writeFile(handle: windows.HANDLE, text: []const u8) !void {
    var rest = text;
    while (rest.len > 0) {
        var n: u32 = 0;
        if (!WriteFile(handle, rest.ptr, @intCast(@min(rest.len, 64 * 1024)), &n, null).toBool()) return error.WriteFailed;
        rest = rest[n..];
    }
}

/// コンソールの文字コードに左右されないように、UTF-16 で書く
fn writeConsole(gpa: std.mem.Allocator, handle: windows.HANDLE, text: []const u8) !void {
    const wide = try std.unicode.wtf8ToWtf16LeAlloc(gpa, text);
    defer gpa.free(wide);
    var rest: []const u16 = wide;
    while (rest.len > 0) {
        var n: u32 = 0;
        if (!WriteConsoleW(handle, rest.ptr, @intCast(@min(rest.len, 8 * 1024)), &n, null).toBool()) return error.WriteFailed;
        if (n == 0) return error.WriteFailed;
        rest = rest[n..];
    }
}

const std_output: u32 = @bitCast(@as(i32, -11));
const std_error: u32 = @bitCast(@as(i32, -12));
const attach_parent: u32 = @bitCast(@as(i32, -1));
const file_type_unknown = 0;
const generic_read_write = 0xC0000000;
const share_read_write = 3;
const open_existing = 3;

extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn GetFileType(handle: windows.HANDLE) callconv(.winapi) u32;
extern "kernel32" fn GetConsoleMode(handle: windows.HANDLE, mode: *u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn AttachConsole(pid: u32) callconv(.winapi) windows.BOOL;
extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, security: ?*anyopaque, disposition: u32, flags: u32, template: ?windows.HANDLE) callconv(.winapi) windows.HANDLE;
extern "kernel32" fn WriteFile(file: windows.HANDLE, buffer: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) windows.BOOL;
extern "kernel32" fn WriteConsoleW(console: windows.HANDLE, buffer: [*]const u16, len: u32, written: *u32, reserved: ?*anyopaque) callconv(.winapi) windows.BOOL;
