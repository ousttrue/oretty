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
        // 上は OS 標準の ConPTY で動く。シェルを動かすテストは、同梱のものでも動かす
        const run = b.addRunArtifact(b.addTest(.{
            .name = "test-pty",
            .root_module = b.createModule(.{ .root_source_file = b.path("src/tests_pty.zig"), .target = target, .optimize = optimize }),
            .filters = test_filters,
        }));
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

    const icon = b.addRunArtifact(b.addExecutable(.{
        .name = "icon",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/icon.zig"), .target = b.graph.host }),
    }));
    const update_icon = b.addUpdateSourceFiles();
    update_icon.addCopyFileToSource(icon.addOutputFileArg("oretty.svg"), "src/icon/oretty.svg");
    update_icon.addCopyFileToSource(icon.addOutputFileArg("oretty.ico"), "src/icon/oretty.ico");
    b.step("icon", "アイコン src/icon を作り直す").dependOn(&update_icon.step);

    const doc = b.addRunArtifact(b.addExecutable(.{
        .name = "config_doc",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/config_doc.zig"), .target = b.graph.host }),
    }));
    doc.addArg(@import("build.zig.zon").version);
    const doc_step = b.step("config-doc", "設定とコマンドの説明 config.html、commands.html、実装ノート notes.html と、JSON Schema を作る");
    for ([_][]const u8{ "config.html", "config.schema.json", "commands.html", "notes.html" }) |name| {
        doc_step.dependOn(&b.addInstallFile(doc.addOutputFileArg(name), name).step);
    }

    for ([_][2][]const u8{ .{ "src/doc.css", "doc.css" }, .{ "src/icon/oretty.svg", "oretty.svg" }, .{ "src/icon/oretty.ico", "favicon.ico" } }) |file| {
        doc_step.dependOn(&b.addInstallFile(b.path(file[0]), file[1]).step);
    }

    const run_step = b.step("run", "oretty を起動する");
    if (target.result.os.tag != .windows and target.result.os.tag != .linux) {
        run_step.dependOn(&b.addFail("Windows と Linux だけに対応しています").step);
        return;
    }
    const wayland_headers = b.option([]const u8, "wayland-headers", "wayland-client.h などのあるフォルダ。Linux 以外から Linux 向けにビルドするときだけ要る");
    const update_url = b.option([]const u8, "update-url", "更新を取ってくる場所（末尾の / はなし）。試すときだけ変える") orelse "https://ousttrue.github.io/oretty";
    const exe = addExe(b, target, optimize, wayland_headers, update_url);
    b.installArtifact(exe);
    if (target.result.os.tag == .linux) {
        // Wayland のアイコンは、app_id と同じ名前の .desktop から決まる
        b.installFile("src/icon/oretty.desktop", "share/applications/oretty.desktop");
        b.installFile("src/icon/oretty.svg", "share/icons/hicolor/scalable/apps/oretty.svg");
    }
    if (bundled) for ([_][]const u8{ "conpty.dll", "OpenConsole.exe" }) |name| {
        b.installBinFile(b.fmt("third_party/conpty/x64/{s}", .{name}), name);
    };
    installLicenses(b, target.result.os.tag, bundled);
    // 隣に置いた ConPTY を使わせるため、インストールしたものを動かす
    const run: *std.Build.Step.Run = .create(b, "run oretty");
    run.addFileArg(.{ .relative = .{ .base = .install_bin, .sub_path = exe.out_filename } });
    run.step.dependOn(b.getInstallStep());
    run_step.dependOn(&run.step);
}

/// 配るときに添えるライセンス文を置く。足したら third_party/LICENSES.md の表にも書く。
fn installLicenses(b: *std.Build, os: std.Target.Os.Tag, conpty: bool) void {
    const Text = struct { []const u8, []const u8 };
    b.installFile("LICENSE", "licenses/oretty.txt");
    for ([_]Text{
        .{ "LICENSES.md", "README.md" },
        .{ "glfw/LICENSE.md", "glfw.md" },
        .{ "imgui/LICENSE.txt", "imgui.txt" },
        .{ "unicode/LICENSE", "unicode.txt" },
        .{ "emoji/LICENSE", "emoji.txt" },
        .{ "zig/LICENSE", "zig.txt" },
        .{ "nerd-fonts/SOURCES.md", "nerd-fonts/SOURCES.md" },
        .{ "nerd-fonts/LICENSE", "nerd-fonts/LICENSE" },
    }) |text| b.installFile(b.fmt("third_party/{s}", .{text[0]}), b.fmt("licenses/{s}", .{text[1]}));
    b.installDirectory(.{
        .source_dir = b.path("third_party/nerd-fonts/licenses"),
        .install_dir = .prefix,
        .install_subdir = "licenses/nerd-fonts/licenses",
    });
    b.installFile("third_party/color-schemes/SOURCES.md", "licenses/color-schemes/SOURCES.md");
    b.installDirectory(.{
        .source_dir = b.path("third_party/color-schemes/licenses"),
        .install_dir = .prefix,
        .install_subdir = "licenses/color-schemes/licenses",
    });
    if (conpty) {
        b.installFile("third_party/conpty/LICENSE", "licenses/conpty.txt");
        b.installFile("third_party/conpty/NOTICE.md", "licenses/conpty-NOTICE.md");
    }
    if (os == .linux) b.installDirectory(.{
        .source_dir = b.path("third_party/glfw/deps/wayland"),
        .install_dir = .prefix,
        .install_subdir = "licenses/wayland",
    });

    // Zig が実行ファイルに組み込むもの。文は Zig に付いてくる
    if (os == .windows) {
        const source: std.Build.LazyPath = .{ .relative = .{ .base = .zig_lib, .sub_path = "libc/mingw/COPYING" } };
        b.getInstallStep().dependOn(&b.addInstallFile(source, "licenses/mingw-w64.txt").step);
    }
}

fn addExe(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, wayland_headers: ?[]const u8, update_url: []const u8) *std.Build.Step.Compile {
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    options.addOption([]const u8, "update_url", update_url);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addOptions("build_options", options);
    // アイコン用のフォントを埋め込む
    mod.addAnonymousImport("symbols", .{ .root_source_file = b.path("third_party/nerd-fonts/font.zig") });
    // 絵文字の名前と、漢字の四角号碼
    mod.addAnonymousImport("unihan", .{ .root_source_file = b.path("third_party/unihan/unihan.zig") });
    mod.addAnonymousImport("emoji", .{ .root_source_file = b.path("third_party/emoji/emoji.zig") });

    if (target.result.os.tag == .windows) mod.addWin32ResourceFile(.{ .file = b.path("src/icon/oretty.rc") });
    mod.addIncludePath(b.path("third_party/glfw/include"));
    const linux = target.result.os.tag == .linux;
    const glfw_root = b.path("third_party/glfw/src");
    const glfw_flags: []const []const u8 = if (linux)
        &.{ "-std=c99", "-D_GLFW_WAYLAND", "-D_DEFAULT_SOURCE", "-DHAVE_MEMFD_CREATE" }
    else
        &.{ "-std=c99", "-D_GLFW_WIN32" };
    mod.addCSourceFiles(.{
        .root = glfw_root,
        .files = &.{
            "context.c",        "init.c",         "input.c",       "monitor.c",
            "platform.c",       "vulkan.c",       "window.c",      "egl_context.c",
            "null_init.c",      "null_monitor.c", "null_window.c", "null_joystick.c",
            "osmesa_context.c",
        },
        .flags = glfw_flags,
    });
    if (linux) {
        mod.addIncludePath(b.path("src/ui/wayland"));
        // ほかの OS からビルドするときに、wayland-client.h などの場所を教える
        if (wayland_headers) |dir| mod.addSystemIncludePath(.{ .cwd_relative = dir });
        mod.addCSourceFiles(.{
            .root = glfw_root,
            .files = &.{
                "wl_init.c",        "wl_monitor.c", "posix_module.c",
                "posix_poll.c",     "posix_time.c", "posix_thread.c",
                "linux_joystick.c",
            },
            .flags = glfw_flags,
        });
        // ファイルのドロップを読む関数には欠陥があるので、何もしないものに替える（third_party/AUDIT.md）
        const no_drop = b.allocator.alloc([]const u8, glfw_flags.len + 1) catch @panic("OOM");
        @memcpy(no_drop[0..glfw_flags.len], glfw_flags);
        no_drop[glfw_flags.len] = "-D_glfwParseUriList=oretty_refuse_uri_list";
        mod.addCSourceFiles(.{ .root = glfw_root, .files = &.{"wl_window.c"}, .flags = no_drop });
    } else mod.addCSourceFiles(.{
        .root = glfw_root,
        .files = &.{
            "win32_module.c", "win32_time.c",    "win32_thread.c",   "win32_init.c",
            "win32_window.c", "win32_monitor.c", "win32_joystick.c", "wgl_context.c",
        },
        .flags = glfw_flags,
    });

    // ImGui の条件コンパイルを、すべてのファイルでそろえる
    // C++ の標準ライブラリは使わない。毎回作ると、配布用のビルドが30秒ほど延びる
    const imgui_flags = [_][]const u8{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-fno-threadsafe-statics", "-DIMGUI_USER_CONFIG=\"imconfig_oretty.h\"", "-DIMGUI_IMPL_GLFW_DISABLE_X11=", "-DGLFW_INCLUDE_NONE" };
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
    mod.addCSourceFiles(.{ .root = b.path("src/ui"), .files = &.{ "imshim.cpp", "color_font.cpp" }, .flags = &imgui_flags });
    if (!linux) for ([_][]const u8{ "gdi32", "user32", "shell32", "imm32", "advapi32", "opengl32" }) |name| mod.linkSystemLibrary(name, .{ .use_pkg_config = .no });

    const exe = b.addExecutable(.{ .name = "oretty", .root_module = mod });
    if (!linux) exe.subsystem = .windows; // 黒いコンソール画面を出さない
    return exe;
}
