const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filters = b.option(
        []const []const u8,
        "test-filter",
        "名前に一致するテストだけを動かす（複数指定可）",
    ) orelse &.{};

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            // Linux では iconv に libc を使う
            .link_libc = if (target.result.os.tag == .linux) true else null,
        }),
        .filters = test_filters,
    });
    const test_step = b.step("test", "単体テストを動かす");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
