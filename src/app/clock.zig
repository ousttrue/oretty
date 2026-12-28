//! OS の時計から、今日の日付（地域の時刻）を得る。

const std = @import("std");
const builtin = @import("builtin");
const Date = @import("../skk/date.zig").Date;

pub fn today() ?Date {
    if (builtin.os.tag == .windows) {
        var t: SystemTime = undefined;
        GetLocalTime(&t);
        return .{ .year = t.year, .month = @intCast(t.month), .day = @intCast(t.day) };
    }
    const now = time(null);
    var t: Tm = undefined;
    if (localtime_r(&now, &t) == null) return null;
    return .{
        .year = std.math.cast(u16, t.year + 1900) orelse return null,
        .month = @intCast(t.month + 1),
        .day = @intCast(t.day),
    };
}

const SystemTime = extern struct { year: u16, month: u16, weekday: u16, day: u16, hour: u16, minute: u16, second: u16, milliseconds: u16 };
extern "kernel32" fn GetLocalTime(out: *SystemTime) callconv(.winapi) void;

/// glibc と musl の struct tm
const Tm = extern struct {
    second: c_int,
    minute: c_int,
    hour: c_int,
    day: c_int,
    month: c_int,
    year: c_int,
    weekday: c_int,
    yearday: c_int,
    dst: c_int,
    offset: c_long,
    zone: ?[*:0]const u8,
};
extern "c" fn time(out: ?*c_long) c_long;
extern "c" fn localtime_r(now: *const c_long, out: *Tm) ?*Tm;

test today {
    const date = today().?;
    try std.testing.expect(date.year >= 2026 and date.year < 2200);
    try std.testing.expect(date.month >= 1 and date.month <= 12 and date.day >= 1 and date.day <= 31);
}
