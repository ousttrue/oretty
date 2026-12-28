//! 設定の誤りと警告を、行番号付きで集める。
//! 1つ目で止めずに最後まで調べ、画面にまとめて出せるようにする。

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Severity = enum { warning, err };

pub const Problem = struct {
    line: u32,
    severity: Severity,
    message: []const u8,
};

pub const Problems = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Problem) = .empty,

    pub fn init(gpa: Allocator) Problems {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(self: *Problems) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn add(
        self: *Problems,
        severity: Severity,
        line: u32,
        comptime fmt: []const u8,
        args: anytype,
    ) Allocator.Error!void {
        const a = self.arena.allocator();
        try self.list.append(a, .{
            .line = line,
            .severity = severity,
            .message = try std.fmt.allocPrint(a, fmt, args),
        });
    }

    /// true なら、その設定は使わずに直前の設定を保つ。
    pub fn hasErrors(self: *const Problems) bool {
        for (self.list.items) |problem| if (problem.severity == .err) return true;
        return false;
    }
};
