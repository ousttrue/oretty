//! GLFW 3.5.1 のうち使うものだけの宣言。値は third_party/glfw/include/GLFW/glfw3.h と同じ。
//!
//! ジョイスティックとファイルのドロップの API は足さない（third_party/AUDIT.md）。

const keymap = @import("../app/keymap.zig");

pub const Window = opaque {};

pub const focused = 0x00020001;
pub const iconified = 0x00020002;
pub const maximized = 0x00020008;
pub const scale_to_monitor = 0x0002200C;
pub const context_version_major = 0x00022002;
pub const context_version_minor = 0x00022003;
pub const opengl_profile = 0x00022008;
pub const opengl_core_profile = 0x00032001;
pub const lock_key_mods = 0x00033004;
pub const platform = 0x00050003;
pub const platform_win32 = 0x00060001;
pub const platform_wayland = 0x00060003;
pub const wayland_app_id = 0x00026001;

pub const release = 0;

pub extern fn glfwInitHint(hint: c_int, value: c_int) void;
pub extern fn glfwInit() c_int;
pub extern fn glfwTerminate() void;
pub extern fn glfwGetError(description: ?*?[*:0]const u8) c_int;
pub extern fn glfwWindowHint(hint: c_int, value: c_int) void;
pub extern fn glfwWindowHintString(hint: c_int, value: [*:0]const u8) void;
pub extern fn glfwCreateWindow(width: c_int, height: c_int, title: [*:0]const u8, monitor: ?*anyopaque, share: ?*Window) ?*Window;
pub extern fn glfwDestroyWindow(window: *Window) void;
pub extern fn glfwWindowShouldClose(window: *Window) c_int;
pub extern fn glfwSetWindowTitle(window: *Window, title: [*:0]const u8) void;
pub extern fn glfwSetWindowSize(window: *Window, width: c_int, height: c_int) void;
pub extern fn glfwGetWindowSize(window: *Window, width: *c_int, height: *c_int) void;
pub extern fn glfwGetFramebufferSize(window: *Window, width: *c_int, height: *c_int) void;
pub extern fn glfwGetWindowContentScale(window: *Window, x: ?*f32, y: ?*f32) void;
pub extern fn glfwGetWindowAttrib(window: *Window, attrib: c_int) c_int;
pub extern fn glfwRequestWindowAttention(window: *Window) void;
pub extern fn glfwSetWindowUserPointer(window: *Window, pointer: ?*anyopaque) void;
pub extern fn glfwGetWindowUserPointer(window: *Window) ?*anyopaque;
pub extern fn glfwSetInputMode(window: *Window, mode: c_int, value: c_int) void;
pub extern fn glfwGetKeyName(key: c_int, scancode: c_int) ?[*:0]const u8;
pub extern fn glfwPollEvents() void;
pub extern fn glfwWaitEventsTimeout(timeout: f64) void;
/// ほかのスレッドから呼んでよい
pub extern fn glfwPostEmptyEvent() void;
pub extern fn glfwMakeContextCurrent(window: ?*Window) void;
pub extern fn glfwSwapInterval(interval: c_int) void;
pub extern fn glfwSwapBuffers(window: *Window) void;
pub extern fn glfwGetKey(window: *Window, key: c_int) c_int;
pub extern fn glfwGetTime() f64;
pub extern fn glfwSetClipboardString(window: ?*Window, text: [*:0]const u8) void;
pub extern fn glfwGetClipboardString(window: ?*Window) ?[*:0]const u8;

pub const KeyFn = fn (window: *Window, key: c_int, scancode: c_int, action: c_int, mods: c_int) callconv(.c) void;
pub const CharFn = fn (window: *Window, c: c_uint) callconv(.c) void;
pub const ScrollFn = fn (window: *Window, x: f64, y: f64) callconv(.c) void;
pub const ButtonFn = fn (window: *Window, button: c_int, action: c_int, mods: c_int) callconv(.c) void;
pub const PosFn = fn (window: *Window, x: f64, y: f64) callconv(.c) void;
pub const WindowFn = fn (window: *Window) callconv(.c) void;
pub const FlagFn = fn (window: *Window, value: c_int) callconv(.c) void;
pub const SizeFn = fn (window: *Window, width: c_int, height: c_int) callconv(.c) void;
pub const ScaleFn = fn (window: *Window, x: f32, y: f32) callconv(.c) void;
pub extern fn glfwSetKeyCallback(window: *Window, callback: ?*const KeyFn) ?*const KeyFn;
pub extern fn glfwSetCharCallback(window: *Window, callback: ?*const CharFn) ?*const CharFn;
pub extern fn glfwSetMouseButtonCallback(window: *Window, callback: ?*const ButtonFn) ?*const ButtonFn;
pub extern fn glfwSetCursorPosCallback(window: *Window, callback: ?*const PosFn) ?*const PosFn;
pub extern fn glfwSetCursorEnterCallback(window: *Window, callback: ?*const FlagFn) ?*const FlagFn;
pub extern fn glfwSetScrollCallback(window: *Window, callback: ?*const ScrollFn) ?*const ScrollFn;
pub extern fn glfwSetWindowRefreshCallback(window: *Window, callback: ?*const WindowFn) ?*const WindowFn;
pub extern fn glfwSetWindowFocusCallback(window: *Window, callback: ?*const FlagFn) ?*const FlagFn;
pub extern fn glfwSetFramebufferSizeCallback(window: *Window, callback: ?*const SizeFn) ?*const SizeFn;
pub extern fn glfwSetWindowContentScaleCallback(window: *Window, callback: ?*const ScaleFn) ?*const ScaleFn;

const num_lock = 0x20;

/// 今押されている修飾キー。マウスの移動には付いてこないので、別に調べる
pub fn currentMods(window: *Window) keymap.Mods {
    const down = struct {
        fn f(w: *Window, left: c_int) bool {
            return glfwGetKey(w, left) != release or glfwGetKey(w, left + 4) != release; // 右側は4つ後ろ
        }
    }.f;
    return .{ .shift = down(window, 340), .ctrl = down(window, 341), .alt = down(window, 342), .super = down(window, 343) };
}

pub fn modsOf(bits: c_int) keymap.Mods {
    return .{ .shift = bits & 1 != 0, .ctrl = bits & 2 != 0, .alt = bits & 4 != 0, .super = bits & 8 != 0 };
}

/// 配列を反映した、Shift なしのキー。修飾キーそのものや、知らないキーは null
pub fn keyOf(key: c_int, scancode: c_int, bits: c_int) ?keymap.Key {
    const named: ?keymap.Named = switch (key) {
        32 => .space,
        256 => .escape,
        257, 335 => .enter,
        258 => .tab,
        259 => .backspace,
        260 => .insert,
        261 => .delete,
        262 => .right,
        263 => .left,
        264 => .down,
        265 => .up,
        266 => .pageup,
        267 => .pagedown,
        268 => .home,
        269 => .end,
        283 => .printscreen,
        284 => .pause,
        348 => .menu,
        290...313 => @fromBackingInt(@intCast(@backingInt(keymap.Named.f1) + @as(u8, @intCast(key - 290)))),
        // テンキーは、NumLock が切れていれば移動キー
        320...330 => if (bits & num_lock != 0) null else switch (key) {
            320 => .insert,
            321 => .end,
            322 => .down,
            323 => .pagedown,
            324 => .left,
            325 => return null,
            326 => .right,
            327 => .home,
            328 => .up,
            329 => .pageup,
            else => .delete,
        },
        else => null,
    };
    if (named) |n| return .{ .named = n };
    const std = @import("std");
    const name = std.mem.span(glfwGetKeyName(key, scancode) orelse return null);
    const len = std.unicode.utf8ByteSequenceLength(if (name.len > 0) name[0] else return null) catch return null;
    if (len != name.len) return null;
    const c = std.unicode.utf8Decode(name) catch return null;
    if (c <= 0x20 or c == 0x7F) return null;
    // 設定の書き方に合わせて小文字にそろえる
    return .{ .char = if (c >= 'A' and c <= 'Z') c + 32 else c };
}

comptime {
    if (@import("builtin").os.tag == .linux) @export(&refuseUriList, .{ .name = "oretty_refuse_uri_list" });
}

/// GLFW の Wayland 版は、落とされたファイルの一覧を必ず読み、そこに欠陥がある（third_party/AUDIT.md）。
/// build.zig で、読む関数の代わりにこれを呼ばせる
fn refuseUriList(_: ?[*:0]u8, count: *c_int) callconv(.c) ?*anyopaque {
    count.* = 0;
    return null;
}
