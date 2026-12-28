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
    const bundled = target.result.os.tag == .windows and target.result.cpu.arch == .x86_64;
    if (bundled) {
        // OS 標準と同梱の、両方の ConPTY で動かす
        const run = b.addRunArtifact(tests);
        run.setName("run test (同梱の ConPTY)");
        run.setEnvironmentVariable("ORETTY_TEST_CONPTY", "third_party/conpty/x64");
        test_step.dependOn(&run.step);
    }

    // 表はリポジトリに入れてあるので、データを替えたときだけ動かす
    const table = b.addRunArtifact(b.addExecutable(.{
        .name = "width_table",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/width_table.zig"), .target = b.graph.host }),
    }));
    table.addFileArg(b.path("third_party/unicode/EastAsianWidth.txt"));
    table.addFileArg(b.path("third_party/unicode/DerivedGeneralCategory.txt"));
    const update = b.addUpdateSourceFiles();
    update.addCopyFileToSource(table.addOutputFileArg("width_table.zig"), "src/vt/width_table.zig");
    b.step("width-table", "文字幅の表 src/vt/width_table.zig を作り直す").dependOn(&update.step);

    const run_step = b.step("run", "oretty を起動する");
    if (target.result.os.tag != .windows) {
        // Wayland の対応はこれから
        run_step.dependOn(&b.addFail("実行ファイルは、今は Windows 向けだけです").step);
        return;
    }
    const exe = addExe(b, target, optimize);
    b.installArtifact(exe);
    if (bundled) for ([_][]const u8{ "conpty.dll", "OpenConsole.exe" }) |name| {
        b.installBinFile(b.fmt("third_party/conpty/x64/{s}", .{name}), name);
    };
    // 隣に置いた ConPTY を使わせるため、インストールしたものを動かす
    const run: *std.Build.Step.Run = .create(b, "run oretty");
    run.addFileArg(.{ .relative = .{ .base = .install_bin, .sub_path = "oretty.exe" } });
    run.step.dependOn(b.getInstallStep());
    run_step.dependOn(&run.step);
}

fn addExe(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    mod.addOptions("build_options", options);
    // アイコン用のフォントを埋め込む
    mod.addAnonymousImport("symbols", .{ .root_source_file = b.path("third_party/nerd-fonts/font.zig") });

    mod.addIncludePath(b.path("third_party/glfw/include"));
    mod.addCSourceFiles(.{
        .root = b.path("third_party/glfw/src"),
        .files = &.{
            "context.c",        "init.c",          "input.c",          "monitor.c",
            "platform.c",       "vulkan.c",        "window.c",         "egl_context.c",
            "null_init.c",      "null_monitor.c",  "null_window.c",    "null_joystick.c",
            "win32_module.c",   "win32_time.c",    "win32_thread.c",   "win32_init.c",
            "win32_window.c",   "win32_monitor.c", "win32_joystick.c", "wgl_context.c",
            "osmesa_context.c",
        },
        .flags = &.{ "-std=c99", "-D_GLFW_WIN32" },
    });

    // ImGui の条件コンパイルを、すべてのファイルでそろえる
    const imgui_flags = [_][]const u8{ "-std=c++17", "-DIMGUI_USER_CONFIG=\"imconfig_oretty.h\"" };
    mod.addIncludePath(b.path("src/ui"));
    mod.addIncludePath(b.path("third_party/imgui"));
    mod.addCSourceFiles(.{
        .root = b.path("third_party/imgui"),
        .files = &.{
            "imgui.cpp",                    "imgui_draw.cpp",
            "imgui_tables.cpp",             "imgui_widgets.cpp",
            "backends/imgui_impl_glfw.cpp", "backends/imgui_impl_opengl3.cpp",
        },
        .flags = &imgui_flags,
    });
    mod.addCSourceFiles(.{ .root = b.path("src/ui"), .files = &.{"imshim.cpp"}, .flags = &imgui_flags });
    for ([_][]const u8{ "gdi32", "user32", "shell32", "imm32", "advapi32", "opengl32" }) |name| mod.linkSystemLibrary(name, .{ .use_pkg_config = .no });

    const exe = b.addExecutable(.{ .name = "oretty", .root_module = mod });
    exe.subsystem = .windows; // 黒いコンソール画面を出さない
    return exe;
}
