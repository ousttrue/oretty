//! ウィンドウとイベントループ。

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const glfw = @import("../ui/glfw.zig");
const im = @import("../ui/imshim.zig");
const grid_view = @import("../ui/grid_view.zig");
const pty = @import("../pty/pty.zig");
const max_size = @import("../vt/core.zig").max_size;
const Config = config_mod.Config;
const Action = @import("action.zig").Action;
const Chord = @import("keymap.zig").Chord;
const Router = @import("input_router.zig").Router;
const Pane = @import("pane.zig").Pane;
const tabs_mod = @import("tabs.zig");
const Tab = tabs_mod.Tab;
const Layout = tabs_mod.Layout;
const locate = if (builtin.os.tag == .windows) @import("../font/locate_windows.zig") else @import("../font/locate_linux.zig");

const wayland = builtin.os.tag == .linux;
const font_file = @import("../font/font_file.zig");
const bitmap_glyphs = @import("../font/bitmap_glyphs.zig");
const mouse_encoder = @import("../vt/mouse_encoder.zig");
const cwd_mod = @import("cwd.zig");
const url_mod = @import("url.zig");
const Place = @import("../vt/grid.zig").Place;
const config_mod = @import("config.zig");
const copy_notice = @import("copy_notice.zig");
const rules_mod = @import("rules.zig");
const setup = @import("setup.zig");
const CopyNotice = copy_notice.Notice;
const Problems = @import("problems.zig").Problems;
const Watcher = @import("watcher.zig").Watcher;
const skk_mod = @import("skk.zig");
const skk_view = @import("../ui/skk_view.zig");
const copy_view = @import("../ui/copy_view.zig");
const scrollbar = @import("scrollbar.zig");
const CopyMode = @import("copy_mode.zig").CopyMode;
const image_view = @import("../ui/image_view.zig");
const settings_mod = @import("settings.zig");
const installed = @import("../font/installed.zig");
const variable = @import("../font/variable.zig");
const update = @import("update.zig");
const Settings = settings_mod.Settings;
const palette_mod = @import("palette.zig");
const schemes = @import("schemes.zig");
const window_size = @import("window_size.zig");
const WindowSize = window_size.WindowSize;
const Palette = palette_mod.Palette;
const palette_view = @import("../ui/palette_view.zig");
const glyphs = @import("glyphs.zig");
const glyph_view = @import("../ui/glyph_view.zig");
const settings_view = @import("../ui/settings_view.zig");
const Composer = @import("composer.zig").Composer;

/// 1回の描画までに反映する出力の上限。大量の出力の最中でも、入力と描画を止めない
const pump_limit = 128 * 1024;
/// タブが多くても、1つにつきこれだけは進める
const pump_least = 32 * 1024;
/// マウスの操作や配置の変更の後、ImGui の表示が落ち着くまでに描く回数
/// Wayland で、続けて描くときの最短の間隔（秒）
const min_frame_gap = 1.0 / 120.0;
/// アプリが描き直しの終わりを知らせてこなくても、これより長くは待たない（秒）
const max_hold = 0.1;
const settle_frames = 3;
/// 枠の端からこの幅までは、境目をつかむ場所かもしれない
const edge = 8;
/// 画面の下に出す知らせの余白
const padding = 2;

/// 開き直す理由
const Asking = enum { update, restart };

/// ペインの余白（画素）
const Margin = struct { left: f32 = 0, top: f32 = 0, right: f32 = 0, bottom: f32 = 0 };
const wheel_lines = 3;
/// 続けて押したとみなす間隔（秒）
const multi_click = 0.4;
/// 端の外まで引いている間、1行ずつ送る間隔（秒）
const autoscroll = 0.03;
const min_font_size = 4;
const max_font_size = 96;

pub const App = struct {
    gpa: Allocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    window: *glfw.Window,
    /// 設定ファイルが変わると、中身を入れ替える
    config: *Config,
    watcher: Watcher,
    /// 設定ファイルが変わったが、まだ読み直していない
    stale: bool = false,
    /// 終わるまで持つもの
    arena: std.heap.ArenaAllocator,
    /// フォントのデータ
    font_arena: std.heap.ArenaAllocator,
    fonts: grid_view.Fonts,
    font_size: f32,
    /// 設定画面とパレットの文字の大きさ。設定画面を開いている間は変えない
    panel_font_size: f32 = 12,
    router: Router = .{},
    textures: image_view.Cache,
    skk: skk_mod.Skk,
    tabs: tabs_mod.Tabs,
    /// null なら配置を保存しない
    layout_path: ?[]const u8 = null,
    window_path: ?[]const u8 = null,
    /// 次の起動で使う大きさ
    window_size: WindowSize,
    /// 一度でもシェルを起動できたか。できなければ、前の配置を残す
    started: bool = false,
    /// 最後のタブが閉じたか、更新して開き直す
    quit: bool = false,
    /// 終わった後に、もう一度起動する
    relaunch: bool = false,
    /// この機械の名前
    host: []const u8,
    host_buf: cwd_mod.HostBuf = undefined,
    updater: update.Updater,
    /// 自分の実行ファイルと、そのあるフォルダ
    exe: []const u8,
    folder: []const u8,
    /// 今の版。配布したものでなければ null で、更新できない
    version: ?[]const u8 = null,
    /// 開き直してよいか尋ねている
    asking: ?Asking = null,
    /// ImGui に選ばせている途中のタブ
    want_focus: ?*Tab = null,
    /// SKK の候補を消してよいか尋ねている入力
    confirming: ?*Composer = null,
    /// 設定画面。閉じていれば null
    settings: ?Settings = null,
    /// 設定画面で選べるフォント。画面を開くたびに調べ直す
    installed_fonts: std.heap.ArenaAllocator,
    /// 最後に描いたときの、設定画面の範囲
    settings_area: tabs_mod.Area = .{},
    /// コマンドパレット。開いていれば、すべてのキーを受ける
    palette: ?Palette = null,
    /// 絵文字とアイコン、または漢字の一覧。パレットと同時には開かない
    picker: ?glyphs.Picker = null,
    /// 一覧の中身。初めて開いたときに作る
    catalogs: std.EnumArray(glyphs.Catalog.Kind, ?glyphs.Catalog) = .initFill(null),
    /// パレットか、絵文字とアイコンの一覧の範囲
    palette_area: tabs_mod.Area = .{},
    margin: Margin = .{},
    /// 設定から決まる、いま使う色
    colors: schemes.Scheme,
    /// 描いているタブで、検索に合ったもの
    found: std.ArrayList(@import("selection.zig").Range) = .empty,
    /// パレットで使った順番
    used: palette_mod.Used = .initFill(0),
    used_count: u32 = 0,
    focused: bool = true,
    dirty: bool = true,
    /// 変化がなくても、あと何回描くか
    settle: u8 = 0,
    /// 最後に描いた時刻
    drawn_at: f64 = -1,
    /// アプリが描き直しを始めた時刻。描き直していなければ null
    held_from: ?f64 = null,
    wheel_rest: f64 = 0,
    /// コピーモードのキーの一覧を出す。すべてのタブに効き、保存しない
    copy_hints: bool = true,
    /// 最後に届いた位置
    mouse: [2]f64 = .{ 0, 0 },
    /// 押したままのボタンを受けているタブ
    mouse_tab: ?*Tab = null,
    /// マウスがウィンドウの中にある
    mouse_inside: bool = false,
    /// 前に描いたとき、URL を指していた
    pointing: bool = false,
    /// アプリが付けたリンクの上で押した。引かずに離せば開く
    link_pressed: bool = false,
    /// 左ボタンで選んでいる最中か
    selecting: bool = false,
    clicks: u8 = 0,
    click_time: f64 = -1,
    click_place: Place = .{ .line = 0, .col = 0 },
    scroll_time: f64 = 0,
    /// スクロールバーをつかんでいれば、つまみの上端からの距離。つかんだタブは mouse_tab
    bar_grab: ?f64 = null,
    drag_place: ?Place = null,
    /// 画面の下に出す知らせ。何かキーを押すと消える
    notices: std.ArrayList(Notice) = .empty,
    /// コピーの結果。しばらくすると消える
    copy_notice: ?CopyNotice = null,
    /// コピーしたタブの番号
    copy_tab: c_int = 0,

    const Notice = struct {
        text: []const u8,
        /// 設定を読み直したら消す
        about_config: bool,
    };

    /// できあがった App は動かさないこと。ウィンドウがポインタを持つ
    pub fn init(self: *App, gpa: Allocator, io: std.Io, env: *const std.process.Environ.Map, config: *Config, watcher: Watcher, exe_path: []const u8) !void {
        glfw.glfwInitHint(glfw.platform, if (wayland) glfw.platform_wayland else glfw.platform_win32);
        if (glfw.glfwInit() == 0) return error.WindowUnavailable;
        errdefer glfw.glfwTerminate();
        glfw.glfwWindowHint(glfw.context_version_major, 3);
        glfw.glfwWindowHint(glfw.context_version_minor, 3);
        glfw.glfwWindowHint(glfw.opengl_profile, glfw.opengl_core_profile);
        glfw.glfwWindowHint(glfw.scale_to_monitor, 1);
        if (wayland) glfw.glfwWindowHintString(glfw.wayland_app_id, "oretty");
        const size: WindowSize = size: {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            break :size .load(io, try config_mod.windowPath(arena.allocator(), builtin.os.tag, env) orelse break :size .{});
        };
        glfw.glfwWindowHint(glfw.maximized, @intFromBool(size.maximized));
        const window = glfw.glfwCreateWindow(size.width, size.height, "oretty", null, null) orelse return error.WindowUnavailable;
        errdefer glfw.glfwDestroyWindow(window);
        if (builtin.os.tag == .windows and !size.maximized) fitToScreen(window);
        glfw.glfwMakeContextCurrent(window);
        // Wayland では、隠れている間は画面の更新を待てず、GLFW がその回の絵を捨てる。待たずに、間隔を自分で決める
        glfw.glfwSwapInterval(if (wayland) 0 else 1);
        if (builtin.os.tag == .windows) {
            // 日本語入力は自前で行うので、OS の IME を切り離す
            _ = ImmAssociateContext(glfwGetWin32Window(window), null);
        }
        if (!im.im_init(window)) return error.WindowUnavailable;
        errdefer im.im_shutdown();

        self.* = .{
            .gpa = gpa,
            .io = io,
            .env = env,
            .window = window,
            .config = config,
            .colors = config.colors.resolve(),
            .watcher = watcher,
            .window_size = size,
            .arena = .init(gpa),
            .font_arena = undefined,
            .fonts = undefined,
            .textures = .{ .gpa = gpa },
            .tabs = .{ .gpa = gpa },
            .skk = undefined,
            .host = undefined,
            .updater = .{ .gpa = gpa, .io = io, .env = env, .url = @import("build_options").update_url, .wake = glfw.glfwPostEmptyEvent },
            .installed_fonts = .init(gpa),
            .exe = exe_path,
            .folder = std.fs.path.dirname(exe_path) orelse "",
            .font_size = @floatCast(std.math.clamp(config.font.size, min_font_size, max_font_size)),
        };
        self.host = cwd_mod.hostName(env, &self.host_buf);
        errdefer self.arena.deinit();
        self.font_arena, self.fonts = try self.loadFonts(&config.font);
        errdefer self.font_arena.deinit();
        errdefer self.fonts.deinit();
        self.applyFontSize();

        const dict_path = try config_mod.userDictPath(self.arena.allocator(), builtin.os.tag, env);
        self.layout_path = try config_mod.layoutPath(self.arena.allocator(), builtin.os.tag, env);
        self.window_path = try config_mod.windowPath(self.arena.allocator(), builtin.os.tag, env);
        try self.skk.init(gpa, &config.skk, dict_path);

        glfw.glfwSetWindowUserPointer(window, self);
        glfw.glfwSetInputMode(window, glfw.lock_key_mods, 1);
        _ = glfw.glfwSetKeyCallback(window, onKey);
        _ = glfw.glfwSetCharCallback(window, onChar);
        _ = glfw.glfwSetMouseButtonCallback(window, onButton);
        _ = glfw.glfwSetCursorPosCallback(window, onCursorPos);
        _ = glfw.glfwSetCursorEnterCallback(window, onEnter);
        _ = glfw.glfwSetScrollCallback(window, onScroll);
        _ = glfw.glfwSetWindowFocusCallback(window, onFocus);
        _ = glfw.glfwSetWindowRefreshCallback(window, onRefresh);
        _ = glfw.glfwSetFramebufferSizeCallback(window, onSize);
        _ = glfw.glfwSetWindowContentScaleCallback(window, onScale);
        self.focused = glfw.glfwGetWindowAttrib(window, glfw.focused) != 0;
        self.version = update.installedVersion(self.arena.allocator(), io, self.folder);
        self.openFirst();
    }

    pub fn deinit(self: *App) void {
        self.updater.deinit();
        // 閉じるのを待たされても、覚えたことは先に残す
        self.skk.saveNow(self.io);
        if (self.started) {
            self.saveLayout();
            self.saveWindowSize();
        }
        if (self.palette) |*p| p.deinit();
        if (self.picker) |*p| p.deinit();
        for (&self.catalogs.values) |*catalog| if (catalog.*) |*c| c.deinit();
        if (self.settings) |*s| s.deinit();
        self.installed_fonts.deinit();
        self.tabs.deinit();
        self.skk.deinit();
        self.textures.deinit();
        self.found.deinit(self.gpa);
        im.im_shutdown();
        glfw.glfwDestroyWindow(self.window);
        glfw.glfwTerminate();
        self.router.deinit(self.gpa);
        self.fonts.deinit();
        self.font_arena.deinit();
        self.arena.deinit();
    }

    pub fn notice(self: *App, comptime fmt: []const u8, args: anytype) void {
        self.addNotice(false, fmt, args);
    }

    fn configNotice(self: *App, comptime fmt: []const u8, args: anytype) void {
        self.addNotice(true, fmt, args);
    }

    fn addNotice(self: *App, about_config: bool, comptime fmt: []const u8, args: anytype) void {
        const a = self.arena.allocator();
        const text = std.fmt.allocPrint(a, fmt, args) catch return;
        self.notices.append(a, .{ .text = text, .about_config = about_config }) catch return;
        self.dirty = true;
    }

    // ---- フォント ----

    /// 結果の Fonts は、同じ組の arena のデータを使う
    fn loadFonts(self: *App, font: *const config_mod.Font) !struct { std.heap.ArenaAllocator, grid_view.Fonts } {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        var fonts: grid_view.Fonts = .{ .gpa = self.gpa };
        errdefer fonts.removeAll();
        const a = arena.allocator();
        if (font.family.len > 0 and !self.addFont(a, &fonts, font.family)) {
            self.configNotice("フォントを使えません: {s}", .{font.family});
        }
        for (locate.default_families) |family| {
            if (fonts.list.items.len > 0) break;
            _ = self.addFont(a, &fonts, family);
        }
        if (fonts.list.items.len == 0) return error.NoFont;
        for (font.fallback) |family| {
            if (!self.addFont(a, &fonts, family)) self.configNotice("フォントを使えません: {s}", .{family});
        }
        for (locate.japanese_families) |family| _ = self.addFont(a, &fonts, family);
        const symbols = @import("symbols").symbols;
        const m = font_file.metrics(symbols, 0) orelse return error.NoFont;
        try fonts.add(symbols, 0, m.height_per_em);
        fonts.symbols = @intCast(fonts.list.items.len - 1);
        for (locate.symbol_families) |family| _ = self.addFont(a, &fonts, family);
        fonts.color_emoji = font.color_emoji;
        fonts.icon_scale = @floatCast(font.icon_scale);
        return .{ arena, fonts };
    }

    fn addFont(self: *App, a: Allocator, fonts: *grid_view.Fonts, family: []const u8) bool {
        const found = locate.find(a, self.env, family) orelse return false;
        // 違う名前で、同じものが見つかることがある
        const added = std.fmt.allocPrint(a, "{d}:{s}", .{ found.index, found.path }) catch return false;
        for (fonts.sources.items) |s| if (std.mem.eql(u8, s, added)) return true;
        fonts.sources.append(self.gpa, added) catch return false;
        const data = std.Io.Dir.cwd().readFileAlloc(self.io, found.path, a, .limited(128 * 1024 * 1024)) catch return false;
        // 既定が細い可変フォントは、標準の太さにする
        if (variable.regular(a, data, found.index) catch null) |made| {
            fonts.add(made, 0, (font_file.metrics(made, 0) orelse return false).height_per_em) catch return false;
            return true;
        }
        const m = font_file.metrics(data, found.index) orelse
            // 輪郭がなくても、絵があれば絵文字に使える
            return fonts.addColor(data, found.index, bitmap_glyphs.heightPerEm(data, found.index) orelse return false);
        fonts.add(data, found.index, m.height_per_em) catch return false;
        return true;
    }

    fn applyFontSize(self: *App) void {
        var sx: f32 = 1;
        var sy: f32 = 1;
        glfw.glfwGetWindowContentScale(self.window, &sx, &sy);
        self.fonts.line_height = @floatCast(self.config.font.line_height);
        self.fonts.setSize(self.font_size * 96.0 / 72.0 * sy);
        // 設定画面で大きさを変えている間に組み直すと、押しているボタンが動いてしまう
        if (self.settings == null) self.panel_font_size = self.font_size;
        self.fonts.setPanelSize(self.panel_font_size * 96.0 / 72.0 * sy);
        inline for (comptime std.meta.fieldNames(Margin)) |name| {
            @field(self.margin, name) = @round(@as(f32, @floatFromInt(@field(self.config.padding, name))) * sy);
        }
        self.dirty = true;
    }

    fn setFontSize(self: *App, size: f32) void {
        self.font_size = std.math.clamp(size, min_font_size, max_font_size);
        self.applyFontSize();
    }

    // ---- 設定 ----

    /// 設定ファイルの誤りと警告を出す
    pub fn showProblems(self: *App, problems: *const Problems) void {
        for (problems.list.items) |problem| self.configNotice("{f}", .{problem});
    }

    fn composing(self: *const App) bool {
        if (self.confirming != null) return true;
        if (self.palette) |*p| if (p.editor.busy()) return true;
        if (self.picker) |*p| if (p.editor.busy()) return true;
        if (self.settings) |*s| if (s.editor) |*editor| if (editor.busy()) return true;
        for (self.tabs.list.items) |tab| if (tab.pane.skk.busy() or tab.input().busy()) return true;
        return false;
    }

    fn reloadConfig(self: *App) void {
        const path = self.watcher.path orelse return;
        self.watcher.catchUp(self.io);
        var i: usize = 0;
        while (i < self.notices.items.len) {
            if (self.notices.items[i].about_config) _ = self.notices.orderedRemove(i) else i += 1;
        }
        self.dirty = true;

        var problems: Problems = .init(self.gpa);
        defer problems.deinit();
        const loaded = Config.loadFile(self.gpa, self.io, path, &problems) catch null;
        self.showProblems(&problems);
        var config = loaded orelse return self.configNotice("設定を読み直せないので、前の設定のまま動きます", .{});
        self.skk.reconfigure(self.gpa, &config.skk) catch {
            config.deinit();
            return self.configNotice("メモリが足りないので、前の設定のまま動きます", .{});
        };
        // ここから先は失敗しない。前の設定は、比べ終わるまで残す
        std.mem.swap(Config, self.config, &config);
        defer config.deinit();
        const old = &config;
        const new = self.config;

        if (!eql(old.font.family, new.font.family) or !eql(old.font.fallback, new.font.fallback)) {
            if (self.loadFonts(&new.font)) |loaded_fonts| {
                self.fonts.removeAll();
                self.font_arena.deinit();
                self.font_arena, self.fonts = loaded_fonts;
                self.applyFontSize();
            } else |_| self.configNotice("使えるフォントがないので、前のフォントのままです", .{});
        }
        self.fonts.color_emoji = new.font.color_emoji;
        self.fonts.icon_scale = @floatCast(new.font.icon_scale);
        self.updateColors();
        // 書き換えていなければ、キーで変えた大きさを保つ
        if (old.font.size != new.font.size) {
            self.setFontSize(@floatCast(new.font.size));
        } else if (old.font.line_height != new.font.line_height or !std.meta.eql(old.padding, new.padding)) self.applyFontSize();
        if (!eql(old.skk.dictionaries, new.skk.dictionaries)) {
            self.skk.dictionaries.clearSystem();
            self.loadSystemDictionaries();
        }
        if (!eql(old.terminal.shell, new.terminal.shell) or old.terminal.scrollback != new.terminal.scrollback or
            old.terminal.ambiguous_width != new.terminal.ambiguous_width)
        {
            self.configNotice("terminal の設定は、次に開くタブから使います", .{});
        }
        self.noticeUnsupported();
    }

    /// タブごとの配色と印を決める。試している配色、手で選んだもの、規則、全体の設定の順
    fn updateColors(self: *App) void {
        // 決めた直後は、読み直すまで試した色のままにする
        if (self.stale) return;
        const choosing: ?*const Settings = if (self.settings) |*s| (if (s.choosingScheme()) s else null) else null;
        const for_all = if (choosing) |s| s.tab == null else false;
        var wanted = self.config.colors;
        if (for_all) wanted.scheme = choosing.?.trying() orelse wanted.scheme;
        self.colors = wanted.resolve();
        const home = config_mod.homeDir(builtin.os.tag, self.env);
        for (self.tabs.list.items) |tab| {
            const pane = tab.pane;
            const rule = rules_mod.find(self.config.rules, .{
                .cwd = pane.cwd,
                .host = pane.remote,
                .title = pane.title.items,
                .name = tab.name.items,
            }, home, builtin.os.tag == .windows);
            const by_rule = if (rule) |r| r.scheme else null;
            const chosen = if (for_all) null else if (choosing != null and choosing.?.tab == tab.id)
                choosing.?.trying() orelse by_rule
            else
                tab.scheme orelse by_rule;
            // 全体の設定で1色ずつ変えた分は、別の配色には重ねない
            const colors = if (chosen) |name| schemes.get(name) else self.colors;
            if (tab.setLook(colors, chosen != null, if (rule) |r| r.mark else "")) self.unsettle();
        }
    }

    fn eql(a: anytype, b: @TypeOf(a)) bool {
        if (@TypeOf(a) == []const u8) return std.mem.eql(u8, a, b);
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!eql(x, y)) return false;
        return true;
    }

    /// まだ作っていないので、書いても効かないもの
    fn noticeUnsupported(self: *App) void {
        if (self.config.terminal.ambiguous_width != 1 and !pty.supportsAmbiguousWide()) {
            self.configNotice("terminal.ambiguous_width = 2 は、同梱の ConPTY がないと使えません", .{});
        }
    }

    // ---- コマンドパレット ----

    fn togglePalette(self: *App) void {
        if (self.palette != null) return self.closePalette();
        self.palette = .init(self.gpa, &self.skk.env, &self.used);
        self.unsettle();
    }

    fn closePalette(self: *App) void {
        const p = if (self.palette) |*p| p else return;
        if (self.confirming == &p.editor) self.confirming = null;
        p.deinit();
        self.palette = null;
        self.palette_area = .{};
        // ImGui が、ほかのタブを選ばないようにする
        self.want_focus = self.tabs.focused;
        self.unsettle();
    }

    fn handlePalette(self: *App, p: *Palette, chord: Chord) void {
        self.dirty = true;
        const keymap = &self.config.keymap;
        if (p.capturing) return self.capture(p, chord);
        p.message.clearRetainingCapacity();
        // メモリが足りなければ、そのキーはなかったことにする
        const step = p.editor.press(keymap, chord) catch return;
        self.skk.schedule(glfw.glfwGetTime());
        switch (step.next) {
            .done, .shell, .text => return p.filter(&self.used),
            .confirm_delete => {
                self.confirming = &p.editor;
                return;
            },
            .accept => return self.runChosen(p),
            .cancel => return self.closePalette(),
            .action => |action| return self.performPalette(p, action),
            .pass => {},
        }
        for ([_]@import("action.zig").Context{ .palette, .global }) |context| {
            switch (keymap.get(context, chord) orelse continue) {
                .action => |action| return self.performPalette(p, action),
                .send_text => |text| return self.insertPalette(p, text),
                .none, .pass => return,
            }
        }
    }

    fn performPalette(self: *App, p: *Palette, action: Action) void {
        switch (action) {
            .@"palette.up" => p.move(false),
            .@"palette.down" => p.move(true),
            .@"palette.assign_key" => p.capturing = p.chosen() != null,
            .paste => self.perform(.paste), // 欄に入る
            .@"palette.open", .@"palette.close" => self.closePalette(),
            else => {
                self.closePalette();
                self.perform(action);
            },
        }
    }

    /// 押されたキーを、選んだ操作に割り当てる
    fn capture(self: *App, p: *Palette, chord: Chord) void {
        const action = p.chosen() orelse return;
        const keymap = &self.config.keymap;
        if (keymap.get(.key_capture, chord)) |binding| if (binding == .action) switch (binding.action) {
            .@"key_capture.cancel" => {
                p.capturing = false;
                return;
            },
            .@"key_capture.clear" => return self.assign(p, action, null),
            else => {},
        };
        if (!chord.fitsGlobal()) return; // 使えるキーが押されるまで待つ
        self.assign(p, action, chord);
    }

    fn assign(self: *App, p: *Palette, action: Action, chord: ?Chord) void {
        p.capturing = false;
        const before = if (chord) |c| self.config.keymap.get(.global, c) else null;
        if (before) |b| if (b == .action and b.action == .@"palette.open") {
            return p.say("コマンドパレットを開くキーなので、使えません", .{});
        };
        const path = self.watcher.path orelse return p.say("設定ファイルの場所が決まりません", .{});
        var problems: Problems = .init(self.gpa);
        defer problems.deinit();
        const saved = Config.editFile(self.gpa, self.io, path, .{ .key = .{ action, chord } }, &problems) catch |err| {
            return p.say("保存できません: {s}", .{@errorName(err)});
        };
        if (!saved) {
            for (problems.list.items) |problem| if (problem.severity == .err) return p.say("{s}", .{problem.message});
            return;
        }
        self.stale = true;
        const c = chord orelse return p.say("キーを外しました", .{});
        if (before) |b| if (b == .action and b.action != action) {
            return p.say("{f} を割り当てました。「{s}」からは外れました", .{ c, b.action.description() });
        };
        p.say("{f} を割り当てました", .{c});
    }

    fn insertPalette(self: *App, p: *Palette, text: []const u8) void {
        _ = p.editor.insert(text);
        p.filter(&self.used);
    }

    fn runChosen(self: *App, p: *const Palette) void {
        const action = p.chosen() orelse return;
        self.used_count += 1;
        self.used.set(action, self.used_count);
        self.closePalette();
        self.perform(action);
    }

    // ---- 絵文字とアイコン ----

    fn openPicker(self: *App, kind: glyphs.Catalog.Kind) void {
        const catalog = self.catalogs.getPtr(kind);
        if (catalog.* == null) catalog.* = switch (kind) {
            .named => glyphs.Catalog.init(self.gpa, @import("emoji").list, @import("emoji").dictionary, @import("symbols").symbols),
            .four_corner => glyphs.Catalog.initFourCorner(self.gpa, @import("unihan").four_corner),
        } catch return self.notice("メモリが足りません", .{});
        // フォントは設定で変わるので、開くたびに調べる
        for (catalog.*.?.items, catalog.*.?.missing) |glyph, *missing| missing.* = !self.fonts.canDraw(glyph.char);
        self.picker = .init(self.gpa, &self.skk.env, &catalog.*.?);
        self.unsettle();
    }

    fn closePicker(self: *App) void {
        const p = if (self.picker) |*p| p else return;
        if (self.confirming == &p.editor) self.confirming = null;
        p.deinit();
        self.picker = null;
        self.palette_area = .{};
        self.want_focus = self.tabs.focused;
        self.unsettle();
    }

    fn handlePicker(self: *App, p: *glyphs.Picker, chord: Chord) void {
        self.dirty = true;
        const keymap = &self.config.keymap;
        // メモリが足りなければ、そのキーはなかったことにする
        const step = p.editor.press(keymap, chord) catch return;
        self.skk.schedule(glfw.glfwGetTime());
        switch (step.next) {
            .done, .shell, .text => return p.filter(),
            .confirm_delete => {
                self.confirming = &p.editor;
                return;
            },
            .accept => return self.sendGlyph(p),
            .cancel => return self.closePicker(),
            .action => |action| return self.performPicker(p, action),
            .pass => {},
        }
        for ([_]@import("action.zig").Context{ .palette, .global }) |context| {
            switch (keymap.get(context, chord) orelse continue) {
                .action => |action| return self.performPicker(p, action),
                .send_text => |text| {
                    _ = self.insertText(text);
                    return;
                },
                .none, .pass => return,
            }
        }
    }

    fn performPicker(self: *App, p: *glyphs.Picker, action: Action) void {
        switch (action) {
            .@"palette.up" => p.move(false),
            .@"palette.down" => p.move(true),
            .@"palette.assign_key" => {},
            .paste => self.perform(.paste), // 欄に入る
            .@"palette.close" => self.closePicker(),
            else => {
                // 同じ一覧のキーなら、閉じるだけにする
                const same = action == pickerAction(p.catalog.kind);
                self.closePicker();
                if (!same) self.perform(action);
            },
        }
    }

    fn pickerAction(kind: glyphs.Catalog.Kind) Action {
        return switch (kind) {
            .named => .@"glyph.choose",
            .four_corner => .@"glyph.four_corner",
        };
    }

    /// 選んだ1文字を、開く前にキーを受けていた所へ送る
    fn sendGlyph(self: *App, p: *const glyphs.Picker) void {
        const index = p.chosen() orelse return;
        const catalog = p.catalog;
        catalog.use(index);
        self.closePicker();
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(catalog.items[index].char, &buf) catch return;
        if (self.tabs.focused) |tab| self.sendText(tab, buf[0..len]);
    }

    // ---- 設定画面 ----

    fn toggleSettings(self: *App) void {
        if (self.settings != null) return self.closeSettings();
        self.settings = .init(self.gpa, &self.skk.env);
        _ = self.installed_fonts.reset(.retain_capacity);
        // 調べられなければ、名前を打って決める
        self.settings.?.fonts = installed.list(self.installed_fonts.allocator(), self.io, self.env) catch .{};
        self.unsettle();
    }

    /// 配色の一覧だけを出す。設定画面が開いていれば、その中で選ぶ
    /// もう出していれば閉じる。only は、そのタブだけの配色を選ぶとき
    fn chooseScheme(self: *App, only: ?*const Tab) void {
        if (self.settings) |*s| {
            if (s.choosingScheme()) {
                s.endPick();
                return self.finishScheme();
            }
        } else {
            self.settings = .init(self.gpa, &self.skk.env);
            self.settings.?.scheme_only = true;
        }
        if (only) |tab| self.settings.?.chooseTabScheme(tab.id, tab.scheme) else self.settings.?.chooseScheme(self.config);
        self.unsettle();
    }

    /// 一覧で選んでいるものに決める。タブだけの配色なら、設定には書かない
    fn decide(self: *App, s: *Settings) void {
        const id = s.tab orelse return self.change(s.edit(self.config) catch null);
        if (self.tabs.byId(id)) |tab| tab.scheme = s.trying();
        s.endPick();
    }

    /// 配色を選ぶためだけに開いたのなら、選び終えたときに閉じる
    fn finishScheme(self: *App) void {
        const s = if (self.settings) |*s| s else return;
        if (!s.scheme_only or s.picking != null) return;
        // 保存できなかった理由は、画面を閉じても見せる
        if (s.message.items.len > 0) self.notice("{s}", .{s.message.items});
        self.closeSettings();
    }

    fn closeSettings(self: *App) void {
        const s = if (self.settings) |*s| s else return;
        if (s.editor) |*editor| if (self.confirming == editor) {
            self.confirming = null;
        };
        s.deinit();
        self.settings = null;
        self.settings_area = .{};
        self.applyFontSize();
        // ImGui が、ほかのタブを選ばないようにする
        self.want_focus = self.tabs.focused;
        self.unsettle();
    }

    /// キーを受けている設定画面
    fn activeSettings(self: *App) ?*Settings {
        const s = if (self.settings) |*s| s else return null;
        return if (s.active) s else null;
    }

    fn handleSettings(self: *App, s: *Settings, chord: Chord) void {
        defer self.finishScheme();
        self.dirty = true;
        const keymap = &self.config.keymap;
        if (s.editor) |*editor| {
            // メモリが足りなければ、そのキーはなかったことにする
            const step = editor.press(keymap, chord) catch return;
            self.skk.schedule(glfw.glfwGetTime());
            switch (step.next) {
                .done, .shell, .text => return,
                .pass => {},
                .action => |action| return self.perform(action),
                .confirm_delete => {
                    self.confirming = editor;
                    return;
                },
                .accept => return self.change(s.accept(self.config) catch null),
                .cancel => return s.endEdit(),
            }
        } else if (keymap.get(.settings, chord)) |binding| switch (binding) {
            .action => |action| return self.performSettings(s, action),
            .send_text, .none, .pass => return,
        };
        switch (keymap.get(.global, chord) orelse return) {
            .action => |action| self.perform(action),
            .send_text => |text| _ = self.insertText(text),
            .none, .pass => {},
        }
    }

    fn performSettings(self: *App, s: *Settings, action: Action) void {
        // 配色の一覧を出し入れすると、タブの枠の大きさが変わる
        self.unsettle();
        switch (action) {
            .@"settings.close" => if (s.picking != null) s.endPick() else self.closeSettings(),
            .@"settings.up" => s.move(self.config, false),
            .@"settings.down" => s.move(self.config, true),
            .@"settings.decrease" => self.change(s.step(self.config, false)),
            .@"settings.increase" => self.change(s.step(self.config, true)),
            .@"settings.edit" => self.decide(s),
            .@"settings.reset" => self.change(s.reset(self.config) catch null),
            else => self.perform(action),
        }
    }

    fn settingsEvent(self: *App, event: settings_view.Event) void {
        const s = if (self.settings) |*s| s else return;
        if (event == .none) return;
        defer self.finishScheme();
        self.unsettle();
        if (event == .close) return self.closeSettings();
        if (event == .update) return self.requestUpdate();
        // 尋ねている間は、その欄を残しておく
        if (self.confirming != null) return;
        switch (event) {
            .none, .close, .update => unreachable,
            .pick => |at| {
                s.picking = at;
                self.decide(s);
            },
            .try_choice => |at| s.picking = at,
            .back => s.endPick(),
            .edit => |row| {
                s.select(row);
                self.change(s.edit(self.config) catch null);
            },
            .reset => |row| {
                s.select(row);
                self.change(s.reset(self.config) catch null);
            },
            .step => |e| {
                s.select(e.row);
                s.endEdit();
                self.change(s.step(self.config, e.up));
            },
            .choose => |e| {
                s.select(e.row);
                self.change(.{ .setting = e.row.setting, .value = e.value });
            },
        }
    }

    /// ファイルに書き、読み直させる
    fn change(self: *App, wanted: ?settings_mod.Change) void {
        const c = wanted orelse return;
        const s = if (self.settings) |*s| s else return;
        self.dirty = true;
        const path = self.watcher.path orelse return s.say("設定ファイルの場所が決まりません", .{});
        var problems: Problems = .init(self.gpa);
        defer problems.deinit();
        const saved = Config.editFile(self.gpa, self.io, path, .{ .setting = .{ c.setting, c.value } }, &problems) catch |err| {
            return s.say("保存できません: {s}", .{@errorName(err)});
        };
        if (saved) {
            self.stale = true;
            if (self.composing()) s.say("保存しました。変換を終えると反映します", .{});
            return;
        }
        for (problems.list.items) |problem| if (problem.severity == .err) return s.say("{s}", .{problem.message});
    }

    /// 貼り付けなど、SKK を通さない文字を欄に入れる。欄がなければ false
    fn insertText(self: *App, text: []const u8) bool {
        if (self.palette) |*p| {
            if (!p.capturing) self.insertPalette(p, text);
            return true;
        }
        if (self.picker) |*p| {
            _ = p.editor.insert(text);
            p.filter();
            return true;
        }
        if (self.activeSettings()) |s| {
            // シェルへ送ると驚くので、欄がなければ捨てる
            if (s.editor) |*editor| _ = editor.insert(text);
            return true;
        }
        const tab = self.tabs.focused orelse return false;
        if (!tab.input().insert(text)) return false;
        if (tab.copy) |*c| c.update(tab.pane);
        return true;
    }

    /// 設定画面か、コマンドパレットなどの一覧の上か。閉じていれば、範囲は空
    fn overPanel(self: *App) bool {
        const x, const y = self.mousePixel();
        return self.settings_area.contains(x, y) or self.palette_area.contains(x, y);
    }

    // ---- 更新 ----

    /// 1回目は取ってくるだけ。取ってあれば、入れ替えてよいか尋ねる
    fn requestUpdate(self: *App) void {
        const current = self.version orelse return self.notice("更新できるのは、配布しているビルドだけです", .{});
        if (self.updater.package != null) {
            self.asking = .update;
            self.dirty = true;
            return;
        }
        if (self.updater.busy()) return self.notice("新しい版を調べています", .{});
        self.updater.start(current) catch |err| return self.notice("更新を始められません: {s}", .{@errorName(err)});
        self.notice("新しい版を調べています", .{});
    }

    fn pollUpdate(self: *App) void {
        const outcome = self.updater.poll() orelse return;
        self.notices.clearRetainingCapacity();
        switch (outcome) {
            .latest => self.notice("最新の版です: {s}", .{self.version.?}),
            .failed => |err| self.notice("更新できません: {s}", .{update.errorText(err)}),
            // 打っている途中のキーで答えてしまわないように、ここでは尋ねない
            .ready => if (self.config.keymap.find(.global, .@"app.update")) |chord| {
                self.notice("新しい版を取りました。もう一度 {f} で開き直します: {s}", .{ chord, self.updater.package.?.version });
            } else self.notice("新しい版を取りました。もう一度更新を選ぶと開き直します: {s}", .{self.updater.package.?.version}),
            .found => unreachable,
        }
    }

    // ---- 初期設定 ----

    fn initialize(self: *App) void {
        var text: std.Io.Writer.Allocating = .init(self.gpa);
        defer text.deinit();
        const ok = setup.all(self.gpa, self.io, self.env, self.exe, &text.writer) catch |err| {
            return self.notice("初期設定ができません: {s}", .{@errorName(err)});
        };
        self.notices.clearRetainingCapacity();
        var lines = std.mem.tokenizeScalar(u8, text.written(), '\n');
        while (lines.next()) |line| self.notice("{s}", .{line});
        if (ok) self.asking = .restart;
    }

    /// 開き直すかどうかの答え
    fn answer(self: *App, asking: Asking, chord: Chord) void {
        const binding = self.config.keymap.get(.confirm, chord) orelse return;
        if (binding != .action) return;
        switch (binding.action) {
            .@"confirm.yes" => blk: {
                if (asking == .update) self.updater.install(self.folder) catch |err| {
                    self.notice("更新できません。今の版のまま動きます: {s}", .{update.errorText(err)});
                    break :blk;
                };
                self.relaunch = true;
                self.quit = true;
            },
            .@"confirm.no" => {},
            else => return,
        }
        self.asking = null;
        self.dirty = true;
    }

    // ---- タブ ----

    fn openFirst(self: *App) void {
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const dir = buf[0 .. std.process.executableDirPath(self.io, &buf) catch 0];
        if (!pty.useBundledConpty(self.gpa, self.io, dir)) {
            self.notice("conpty.dll と OpenConsole.exe が oretty.exe の隣にありません。画像は出ません", .{});
        }
        if (!self.restoreLayout()) self.open(null, .{ .target = 0 }, null);
    }

    /// 前に終わったときと同じ配置と作業フォルダで開く。できなければ false
    fn restoreLayout(self: *App) bool {
        const path = self.layout_path orelse return false;
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.gpa, .limited(1024 * 1024)) catch return false;
        defer self.gpa.free(text);
        var saved: [Layout.max_tabs]Layout.Saved = undefined;
        const layout = Layout.parse(text, &saved) orelse return false;
        im.im_layout_load(layout.docks.ptr, layout.docks.len);
        for (layout.tabs) |t| {
            self.open(t.id, null, t.cwd);
            // 同じ理由で失敗し続けるだけなので、残りは試さない
            const tab = self.tabs.byId(t.id) orelse break;
            Pane.cleanTitle(self.gpa, &tab.name, t.name);
        }
        if (self.tabs.byId(layout.tabs[0].id)) |tab| self.focusTab(tab);
        return true;
    }

    fn saveLayout(self: *App) void {
        const path = self.layout_path orelse return;
        var size: usize = 0;
        const docks = im.im_layout_save(&size);
        // 終わるところなので、失敗しても知らせる場所がない
        Layout.save(self.gpa, self.io, path, &self.tabs, docks[0..size]) catch {};
    }

    /// 最大化しているときは、元に戻したときの大きさを残す
    fn rememberSize(self: *App) void {
        if (glfw.glfwGetWindowAttrib(self.window, glfw.iconified) != 0) return;
        self.window_size.maximized = glfw.glfwGetWindowAttrib(self.window, glfw.maximized) != 0;
        if (self.window_size.maximized) return;
        var w: c_int = 0;
        var h: c_int = 0;
        glfw.glfwGetWindowSize(self.window, &w, &h);
        // Wayland では、大きさの単位に拡大率が含まれない
        var scale: f32 = 1;
        if (!wayland) glfw.glfwGetWindowContentScale(self.window, &scale, null);
        self.window_size.set(w, h, scale);
    }

    fn saveWindowSize(self: *App) void {
        // 終わるところなので、失敗しても知らせる場所がない
        if (self.window_path) |path| self.window_size.save(self.io, path) catch {};
    }

    /// シェルを起動して、選ぶ。cwd はすでにないこともある
    fn open(self: *App, id: ?c_int, place: ?Tab.Place, cwd: ?[]const u8) void {
        self.tryOpen(id, place, if (cwd) |path| if (cwd_mod.exists(self.io, path)) path else null else null) catch |err| self.notice("シェルを起動できません: {s}", .{switch (err) {
            error.CommandNotFound => "コマンドが見つかりません",
            error.EmptyCommand => "terminal.shell が空です",
            error.SpawnFailed => "コマンドを実行できません",
            error.PtyUnavailable => "擬似端末を作れません",
            error.OutOfMemory => "メモリが足りません",
        }});
    }

    fn tryOpen(self: *App, id: ?c_int, place: ?Tab.Place, cwd: ?[]const u8) !void {
        var env = try pty.environment(self.gpa, self.env, @import("build_options").version);
        defer env.deinit();
        var command: pty.Command = try .init(self.gpa, self.io, &env, self.config.terminal.shell);
        defer command.deinit();
        // 正しい大きさは、最初に描くときに分かる
        const size: pty.Size = if (self.tabs.focused) |tab| tab.pane.size else if (self.framebuffer()) |area| self.gridSize(area) else .{ .cols = 80, .rows = 24 };
        const pane: *Pane = try .create(self.gpa, self.io, .{
            .size = size,
            .scrollback = self.config.terminal.scrollback,
            .ambiguous_wide = self.config.terminal.ambiguous_width == 2 and pty.supportsAmbiguousWide(),
            .command = &command,
            .env = &env,
            .cwd = cwd,
            .host = self.host,
            .wake = .{ .func = wake },
            .colors = self.colors,
            .skk = &self.skk.env,
        });
        errdefer pane.destroy();
        const tab = try self.tabs.add(pane, id, place);
        self.started = true;
        self.focusTab(tab);
    }

    fn wake(_: ?*anyopaque) void {
        glfw.glfwPostEmptyEvent();
    }

    /// 選んでいるタブと同じ枠か、枠を分けて、同じ作業フォルダで開く
    fn openBeside(self: *App, split: ?tabs_mod.Direction) void {
        const tab = self.tabs.focused;
        self.open(null, .{ .target = if (tab) |t| t.id else 0, .split = split }, if (tab) |t| t.pane.cwd else null);
    }

    fn focusTab(self: *App, tab: *Tab) void {
        if (self.tabs.focused != tab) {
            if (self.tabs.focused) |old| if (self.focused) old.pane.setFocus(false);
            if (self.focused) tab.pane.setFocus(true);
        }
        self.tabs.touch(tab);
        if (self.settings) |*s| s.active = false;
        self.want_focus = tab;
        self.updateTitle();
        self.unsettle();
    }

    fn closeTab(self: *App, tab: *Tab) void {
        if (self.want_focus == tab) self.want_focus = null;
        if (self.confirming == tab.input()) self.confirming = null;
        if (self.mouse_tab == tab) {
            self.mouse_tab = null;
            self.selecting = false;
            self.bar_grab = null;
        }
        const was_focused = self.tabs.focused == tab;
        im.im_tab_remove(tab.id);
        self.tabs.detach(tab);
        tab.destroy(self.gpa);
        self.unsettle();
        const next = self.tabs.focused orelse {
            self.quit = true;
            return;
        };
        if (!was_focused) return;
        if (self.focused) next.pane.setFocus(true);
        self.focusTab(next);
    }

    /// 枠を、中のタブごと閉じる
    fn closeDock(self: *App, dock: u32) void {
        var i = self.tabs.list.items.len;
        while (i > 0) {
            i -= 1;
            const tab = self.tabs.list.items[i];
            if (tab.dock == dock) self.closeTab(tab);
        }
    }

    fn updateTitle(self: *App) void {
        const tab = self.tabs.focused orelse return;
        var buf: [300]u8 = undefined;
        const title = if (tab.title().len == 0) "oretty" else tab.title();
        glfw.glfwSetWindowTitle(self.window, std.fmt.bufPrintSentinel(&buf, "{s}", .{title}, 0) catch "oretty");
    }

    /// ImGui は、変化を何回かに分けて画面に反映する
    fn unsettle(self: *App) void {
        self.settle = settle_frames;
        self.dirty = true;
    }

    /// ウィンドウの描ける範囲（画素）。最小化しているときは null
    fn framebuffer(self: *App) ?tabs_mod.Area {
        var w: c_int = 0;
        var h: c_int = 0;
        glfw.glfwGetFramebufferSize(self.window, &w, &h);
        if (w <= 0 or h <= 0) return null;
        return .{ .width = @floatFromInt(w), .height = @floatFromInt(h) };
    }

    fn gridSize(self: *const App, area: tabs_mod.Area) pty.Size {
        const cells = struct {
            fn f(length: f32, cell: f32) u16 {
                return @intFromFloat(std.math.clamp(@floor(length / cell), 1, max_size));
            }
        }.f;
        return .{
            .cols = cells(area.width - self.margin.left - self.margin.right, self.fonts.cell_width),
            .rows = cells(area.height - self.margin.top - self.margin.bottom, self.fonts.cell_height),
            .cell_width = @intFromFloat(self.fonts.cell_width),
            .cell_height = @intFromFloat(self.fonts.cell_height),
        };
    }

    // ---- ループ ----

    pub fn run(self: *App) void {
        var more = false;
        // 辞書が大きいと少しかかるので、先に画面を出す
        self.frame();
        self.loadDictionaries();
        if (self.version != null) update.cleanUp(self.io, self.folder);
        while (glfw.glfwWindowShouldClose(self.window) == 0) {
            if (more or (self.dirty and self.untilFrame() == 0)) glfw.glfwPollEvents() else glfw.glfwWaitEventsTimeout(self.waitTime());
            if (self.watcher.poll(self.io, glfw.glfwGetTime())) self.stale = true;
            // 打っている途中で規則や候補の並びを変えると混乱するので、終わるまで待つ
            if (self.stale and !self.composing()) {
                self.stale = false;
                self.reloadConfig();
            }
            if (self.selecting) self.dragSelection();
            self.pollUpdate();
            for (self.router.queue.items) |chord| self.handle(chord);
            self.router.clear();
            self.skk.saveIfDue(self.io, glfw.glfwGetTime()) catch |err| {
                self.notice("SKK の個人辞書を保存できません: {s}", .{@errorName(err)});
            };
            more = self.pump();
            if (self.copy_notice) |n| if (glfw.glfwGetTime() >= n.until) {
                self.copy_notice = null;
                self.dirty = true;
            };
            if (self.quit) return;
            self.frame();
            if (self.quit) return;
        }
    }

    /// 届いた出力を反映し、シェルが終わったタブを閉じる。まだ残っていそうなら true
    fn pump(self: *App) bool {
        var more = false;
        const limit = @max(pump_limit / @max(1, self.tabs.list.items.len), pump_least);
        var i: usize = 0;
        while (i < self.tabs.list.items.len) {
            const tab = self.tabs.list.items[i];
            if (tab.pane.pump(limit)) more = true;
            self.afterOutput(tab);
            if (tab.pane.shell.finished() != null) self.closeTab(tab) else i += 1;
        }
        self.held_from = for (self.tabs.list.items) |tab| {
            if (tab.visible and tab.pane.vt.modes().synchronized) break self.held_from orelse glfw.glfwGetTime();
        } else null;
        return more;
    }

    /// 何も起きないときに眠る長さ（秒）
    fn waitTime(self: *const App) f64 {
        if (self.dirty) return self.untilFrame();
        if (self.selecting) return autoscroll;
        var at: f64 = std.math.inf(f64);
        if (self.watcher.path != null) at = self.watcher.next;
        if (self.skk.save_at) |save| at = @min(at, save);
        if (self.copy_notice) |n| at = @min(at, n.until);
        return std.math.clamp(at - glfw.glfwGetTime(), 0.01, 10);
    }

    /// 次に描いてよくなるまでの長さ（秒）
    fn untilFrame(self: *const App) f64 {
        var at: f64 = if (self.held_from) |from_time| from_time + max_hold else 0;
        // Windows では画面の更新を待つので、描きすぎない
        if (wayland) at = @max(at, self.drawn_at + min_frame_gap);
        return @max(0, at - glfw.glfwGetTime());
    }

    fn loadDictionaries(self: *App) void {
        self.skk.loadUser(self.io) catch |err| {
            self.notice("SKK の個人辞書を読めません。上書きもしません: {s}", .{@errorName(err)});
        };
        self.loadSystemDictionaries();
        self.noticeUnsupported();
    }

    fn loadSystemDictionaries(self: *App) void {
        const home = config_mod.homeDir(builtin.os.tag, self.env);
        for (self.config.skk.dictionaries) |written| {
            const path = config_mod.expandHome(self.arena.allocator(), written, home) catch return;
            self.skk.dictionaries.addSystemFile(self.io, path) catch |err| switch (err) {
                error.FileNotFound => self.configNotice("SKK の辞書がありません: {s}（置き方は、コマンドパレットの「初期設定」か oretty --init で表示します）", .{written}),
                else => self.configNotice("SKK の辞書を読めません: {s}: {s}", .{ written, @errorName(err) }),
            };
        }
    }

    fn afterOutput(self: *App, tab: *Tab) void {
        const pane = tab.pane;
        if (pane.title_changed) {
            pane.title_changed = false;
            self.dirty = true; // タブ名
            if (tab == self.tabs.focused) self.updateTitle();
        }
        if (pane.moved) {
            pane.moved = false;
            if (self.config.rules.len > 0) self.dirty = true;
        }
        if (pane.clipboard) |clipboard| {
            pane.clipboard = null;
            defer if (clipboard == .text) self.gpa.free(clipboard.text);
            self.noticeCopy(tab, true, if (!self.config.terminal.clipboard_write) .forbidden else switch (clipboard) {
                .text => |text| self.copy(text),
                .unreadable => .unreadable,
                .too_long => .too_long,
            });
        }
        if (pane.bell) {
            pane.bell = false;
            if (!self.focused) glfw.glfwRequestWindowAttention(self.window);
        }
    }

    /// 変化があれば描く。大きさを変えている間は、OS の側から呼ばれる
    fn frame(self: *App) void {
        const window = self.framebuffer() orelse {
            // 見えていない間に描くと、待たずに回り続けてしまう
            self.dirty = false;
            return;
        };
        for (self.tabs.list.items) |tab| {
            if (tab.pane.dirty and tab.visible) self.dirty = true;
            tab.pane.dirty = false;
        }
        if (!self.dirty or self.untilFrame() > 0) return;
        self.drawn_at = glfw.glfwGetTime();
        self.settle -|= 1;
        self.dirty = self.settle > 0;

        self.updateColors();
        self.textures.sweep(self.tabs.list.items);
        im.im_new_frame();
        for (self.tabs.list.items) |tab| if (tab.place) |place| {
            im.im_tab_place(tab.id, place.target, if (place.split) |split| @backingInt(split) else -1);
            tab.place = null;
        };
        im.im_dock_begin();
        if (self.want_focus) |tab| im.im_tab_focus(tab.id);
        // 描いている途中で移ることがあるので、最後の答えを使う
        var reported: ?*Tab = null;
        var closed: ?*Tab = null;
        for (self.tabs.list.items) |tab| {
            const state = self.drawTab(tab);
            if (state.close) closed = tab;
            if (state.focused) reported = tab;
        }
        for (self.tabs.list.items) |tab| if (tab.mark().len > 0) self.drawMark(tab);
        var panel: settings_view.Shown = .{};
        if (self.settings) |*s| {
            panel = settings_view.draw(s, self.config, .{
                .version = self.version orelse "oretty " ++ @import("build_options").version ++ "（自分でビルドしたもの）",
                .button = if (self.version == null) null else if (self.updater.package != null) "更新して開き直す" else "新しい版を調べる",
            }, self.fonts.panel.cell_width, self.fonts.panel.text_height);
            const a = panel.area;
            self.settings_area = .{ .x = a.x, .y = a.y, .width = a.width, .height = a.height };
        }
        var listed: palette_view.Shown = .{};
        if (self.palette) |*p| {
            listed = palette_view.draw(p, &self.config.keymap, self.fonts.panel.cell_width, self.fonts.panel.text_height);
            const a = listed.area;
            self.palette_area = .{ .x = a.x, .y = a.y, .width = a.width, .height = a.height };
        }
        var picked: glyph_view.Shown = .{};
        if (self.picker) |*p| {
            picked = glyph_view.draw(p, &self.fonts);
            const a = picked.area;
            self.palette_area = .{ .x = a.x, .y = a.y, .width = a.width, .height = a.height };
        }
        im.im_draw_front();
        // 手前に描くので、パレットに隠れる欄は描かない
        if (self.palette) |*p| {
            settings_view.drawEditor(&p.editor, self.config, &self.fonts, listed.field, window.height);
        } else if (self.picker) |*p| {
            settings_view.drawEditor(&p.editor, self.config, &self.fonts, picked.field, window.height);
        } else if (self.settings) |*s| if (s.editor) |*editor| {
            settings_view.drawEditor(editor, self.config, &self.fonts, panel.field, window.height);
        };
        if (self.asking) |asking| switch (asking) {
            .update => self.drawConfirm("更新して開き直しますか？ シェルはすべて終わります。", self.updater.package.?.version, window.width, window.height),
            .restart => self.drawConfirm("oretty を開き直しますか？ シェルはすべて終わります。", "", window.width, window.height),
        } else if (self.confirming) |input| if (input.top().view().candidate) |c| {
            self.drawConfirm("個人辞書から消しますか？", c.word, window.width, window.height);
        };
        // 尋ねている行には重ねない
        self.drawNotices(window.width, window.height - if (self.asking != null) self.fonts.cell_height + 2 * padding else 0);
        self.drawCopyNotice();
        im.im_render();
        glfw.glfwSwapBuffers(self.window);

        // 選ばせている途中なら、ImGui の答えは古い
        if (self.want_focus == null) if (reported) |tab| if (tab != self.tabs.focused) self.focusTab(tab);
        if (self.want_focus == reported or self.settle == 0) self.want_focus = null;
        if (closed) |tab| self.closeTab(tab);
        self.settingsEvent(panel.event);
        if (self.palette) |*p| if (self.confirming == null) {
            if (listed.clicked) |i| {
                p.selected = i;
                p.capturing = false;
                self.runChosen(p);
            } else if (listed.assign) |i| {
                p.selected = i;
                p.capturing = true;
                self.unsettle();
            } else if (listed.close) self.closePalette();
        };
        if (self.picker) |*p| if (self.confirming == null) {
            if (picked.clicked) |i| {
                p.selected = i;
                self.sendGlyph(p);
            } else if (picked.close) self.closePicker();
        };
    }

    fn drawTab(self: *App, tab: *Tab) im.Tab {
        const pane = tab.pane;
        var name: [Pane.max_title + 40]u8 = undefined;
        var state: im.Tab = undefined;
        const its = tab.colors orelse self.colors;
        im.im_tab_begin(tab.id, tabName(tab, &name), if (tab.own_colors) &.{
            .text = color(its.foreground),
            .back = color(its.background),
            .front = color(its.selection),
            .line = color(its.ansi[4]),
        } else null, &state);
        defer im.im_tab_end();
        const header = self.headerHeight(state.height);
        tab.area = .{ .x = state.x, .y = state.y + header, .width = state.width, .height = state.height - header };
        tab.visible = state.visible;
        tab.dock = state.dock;
        tab.order = state.order;
        if (!state.visible) return state;

        pane.resize(self.gridSize(tab.area));
        pane.dirty = false;
        const x = tab.area.x + self.margin.left;
        const y = tab.area.y + self.margin.top;
        // 続けられなくなっていれば出る
        if (tab.copy) |*c| if (c.cursor(pane) == null) tab.endCopy();
        const copying: ?*CopyMode = if (tab.copy) |*c| c else null;
        const reverse = pane.vt.modes().reverse;
        const colors: grid_view.Colors = .init(pane.vt.palette(), &its);
        im.im_rect(tab.area.x, tab.area.y, tab.area.x + tab.area.width, tab.area.y + tab.area.height, color(if (reverse) colors.foreground else colors.background));
        if (header > 0) self.drawHeader(tab, &its, header);
        const pos = pane.vt.cursor();
        const input = tab.input();
        const base = pane.skk.root.view();
        const top = input.top().view();
        const line = input.topLine();
        const typing = pane.skk.busy();
        const active = self.focused and tab == self.tabs.focused and line == null and self.activeSettings() == null and self.palette == null and self.picker == null;
        const cursor: ?grid_view.Cursor = if (copying) |c| .{
            .line = c.cursor(pane).?.line,
            .col = c.cursor(pane).?.col,
            .shape = .block,
            .focused = active,
            .color = copy_view.accent,
        } else if (pane.vt.modes().cursor_visible and !typing) .{
            .line = pane.grid.firstVisible() + pos.row,
            .col = @min(pos.col, pane.grid.size.cols - 1),
            .shape = pane.cursor_shape orelse .block,
            .focused = active,
            .color = (if (pane.skk.root.enabled) skk_view.cursorColor(&base) else null) orelse pane.vt.palette().changed[@import("../vt/palette.zig").Palette.cursor],
        } else null;
        const pointed = self.pointedUrl(tab);
        defer if (pointed) |p| self.gpa.free(p.url);
        if (pointed != null) im.im_hand();
        if (tab == self.inside() and (pointed != null) != self.pointing) {
            self.pointing = pointed != null;
            self.unsettle(); // マウスの形は、次の回に変わる
        }
        self.found.clearRetainingCapacity();
        if (copying) |c| c.query.visible(&pane.grid, pane.visibleTop(), pane.grid.size.rows, self.gpa, &self.found) catch {};
        grid_view.draw(&self.fonts, &colors, &pane.grid, pane.visibleTop(), x, y, reverse, cursor, pane.selectedRange(), self.found.items, if (pointed) |p| .{ .range = p.range, .link = p.link } else null, .{
            .cache = &self.textures,
            .layer = pane.images.active(&pane.grid),
            .size = pane.grid.size,
            .top = pane.visibleTop(),
            .x = x,
            .y = y,
            .cell_width = self.fonts.cell_width,
            .cell_height = self.fonts.cell_height,
        });
        // 名前や探す文字を打っている間は、シェルのほうの未確定文字列は出さない
        const own_line = tab.rename != null or copying != null;
        const row: u16 = if (copying) |c| @intCast(c.cursor(pane).?.line -| pane.visibleTop()) else 0;
        const last = pane.grid.size.rows - 1;
        skk_view.draw(&self.fonts, .{
            .base = if (pane.skk.root.enabled and !own_line) &base else null,
            .line = if (line) |l| .{
                .prompt = if (input.prompt().len > 0) input.prompt() else if (tab.rename != null) "タブ名: " else if (copying) |c| c.prompt() else "",
                .before = l.before(),
                .after = l.after(),
            } else null,
            .top = if (input.top().enabled and (copying == null or line != null)) &top else null,
        }, self.config.skk.candidate_keys, .{
            .x = x,
            .y = y,
            .cols = pane.grid.size.cols,
            .rows = pane.grid.size.rows,
            // 履歴を見ている間は、カーソルは画面の外にある
            .cursor = if (pane.top == null) .{ .row = pos.row, .col = @min(pos.col, pane.grid.size.cols - 1) } else null,
            .status = self.confirming == null,
            // 検索の欄は一番下。カーソルが隠れるなら一番上
            .line_row = if (copying == null) null else if (row == last) 0 else last,
            .width = pane.width,
        });
        if (copying) |c| {
            tab.copy_buttons = copy_view.draw(&self.fonts, pane, c, tab.area, row);
            // 検索の欄に打っている間は、このキーは効かない
            if (c.field == null and self.copy_hints) copy_view.drawHints(&self.fonts, pane, &self.config.keymap, tab.area, tab.copy_buttons, row);
        }
        if (self.scrollbarOf(tab)) |bar| copy_view.drawScrollbar(bar, copying != null);
        if (pointed) |p| {
            // 見た目と違う所へ飛ばすリンクがあるので、行き先を見せる
            const url_row: f32 = if (self.pointer(tab).cell.row == last) 0 else @floatFromInt(last);
            const url_y = y + url_row * self.fonts.cell_height;
            const right = @min(x + @as(f32, @floatFromInt(p.url.len + 2)) * self.fonts.cell_width, tab.area.x + tab.area.width);
            im.im_rect(x, url_y, right, url_y + self.fonts.cell_height, 0xFF403020);
            self.fonts.drawText(p.url, x + self.fonts.cell_width, url_y, right, 0xFFF0F0F0);
        }
        return state;
    }

    /// ペインの一番上に出す題名の行の高さ。低いペインでは、シェルの行を残すために出さない
    fn headerHeight(self: *const App, height: f32) f32 {
        const ch = self.fonts.cell_height;
        return if (height < 4 * ch) 0 else ch;
    }

    /// タブ名の帯では切れてしまう長い題名を、ペインの幅いっぱいに出す
    fn drawHeader(self: *App, tab: *const Tab, colors: *const schemes.Scheme, height: f32) void {
        const a = tab.area;
        const x1 = a.x + a.width;
        const back = if (tab == self.tabs.focused) colors.selection else mix(colors.background, colors.foreground);
        im.im_rect(a.x, a.y - height, x1, a.y, color(back));
        var numbered: [32]u8 = undefined;
        self.fonts.drawTextCut(shownTitle(tab, &numbered), a.x + self.margin.left, a.y - height, x1 - self.margin.right, color(colors.foreground));
    }

    /// キーを受けないペインの題名の背景。中身と見分けられるくらいに、文字の色を少し混ぜる
    fn mix(back: grid_view.Rgb, front: grid_view.Rgb) grid_view.Rgb {
        var out = back;
        for (&out, front) |*b, f| b.* = @intCast((@as(u16, b.*) * 7 + f) / 8);
        return out;
    }

    fn shownTitle(tab: *const Tab, buf: *[32]u8) []const u8 {
        return if (tab.title().len > 0) tab.title() else std.fmt.bufPrint(buf, "シェル {d}", .{tab.id}) catch unreachable;
    }

    /// ImGui のタブ名は白黒でしか出ないので、空けておいた所に自分で描く
    fn drawMark(self: *App, tab: *const Tab) void {
        var area: im.Area = .{};
        if (!im.im_label_begin(tab.id, &area)) return;
        defer im.im_label_end();
        const fonts = &self.fonts;
        const line_height = fonts.line_height;
        const em = fonts.em;
        fonts.line_height = 1;
        fonts.setSize(fonts.panel.em);
        defer {
            fonts.line_height = line_height;
            fonts.setSize(em);
        }
        const text = if (tab.own_colors) color(tab.colors.?.foreground) else 0xFFFFFFFF;
        fonts.drawMark(tab.mark(), area.x, area.y + @round((area.height - fonts.cell_height) / 2), text);
    }

    /// ImGui は `##` から後ろを隠し、`###` から後ろで見分ける
    fn tabName(tab: *const Tab, buf: *[Pane.max_title + 40]u8) [:0]const u8 {
        var numbered: [32]u8 = undefined;
        const title = shownTitle(tab, &numbered);
        // 印は後から描く
        var n: usize = if (tab.mark().len > 0) rules_mod.max_mark_cells + 1 else 0;
        @memset(buf[0..n], ' ');
        for (title) |c| {
            if (c == '#' and n > 0 and buf[n - 1] == '#') continue;
            buf[n] = c;
            n += 1;
        }
        // 末尾の # が、続く ### とつながらないようにする
        const rest = std.fmt.bufPrintSentinel(buf[n..], " ###tab{d}", .{tab.id}, 0) catch unreachable;
        return buf[0 .. n + rest.len :0];
    }

    fn drawConfirm(self: *App, question: []const u8, word: []const u8, width: f32, height: f32) void {
        var buf: [512]u8 = undefined;
        // キーは設定で変えられるので、今の割り当てを出す
        const text = std.fmt.bufPrint(&buf, "{s} はい: {f}  いいえ: {f}{s}{s}{s}", .{
            question,
            self.config.keymap.find(.confirm, .@"confirm.yes") orelse Chord.fromChar('-'),
            self.config.keymap.find(.confirm, .@"confirm.no") orelse Chord.fromChar('-'),
            if (word.len > 0) "  「" else "",
            word,
            if (word.len > 0) "」" else "",
        }) catch question;
        const y = height - self.fonts.cell_height - 2 * padding;
        im.im_rect(0, y, width, height, color(.{ 0x60, 0x48, 0x18 }));
        self.fonts.drawText(text, padding, y + padding, width, color(.{ 0xFF, 0xFF, 0xFF }));
    }

    fn drawNotices(self: *App, width: f32, height: f32) void {
        const ch = self.fonts.cell_height;
        // 長いものは折り返す
        var rows: [16][]const u8 = undefined;
        var shown: usize = 0;
        for (self.notices.items) |item| {
            var rest = item.text;
            while (rest.len > 0 and shown < rows.len) : (shown += 1) {
                const end = self.fonts.fit(rest, width - 2 * padding);
                rows[shown] = rest[0..end];
                rest = rest[end..];
            }
        }
        if (shown == 0) return;
        const top = height - ch * @as(f32, @floatFromInt(shown)) - 2 * padding;
        im.im_rect(0, top, width, height, color(.{ 0x60, 0x28, 0x28 }));
        for (rows[0..shown], 0..) |text, i| {
            const y = top + padding + ch * @as(f32, @floatFromInt(i));
            self.fonts.drawText(text, padding, y, width, color(.{ 0xFF, 0xFF, 0xFF }));
        }
    }

    /// コピーしたタブの右上に出す。下は、シェルのカーソルや SKK のモードがあるので避ける
    fn drawCopyNotice(self: *App) void {
        const n = if (self.copy_notice) |*n| n else return;
        const tab = for (self.tabs.list.items) |tab| {
            if (tab.id == self.copy_tab and tab.visible) break tab;
        } else self.tabs.focused orelse return;
        const ch = self.fonts.cell_height;
        const x1: f32 = @floatCast(tab.area.x + tab.area.width);
        // コピーモードの札には重ねない
        const y = @as(f32, @floatCast(tab.area.y)) + if (tab.copy != null) ch + edge else 0;
        const width = copy_view.widthOf(&self.fonts, n.text()) + 2 * edge;
        const x = @max(@as(f32, @floatCast(tab.area.x)), x1 - width);
        im.im_rect(x, y, x1, y + ch + 2 * padding, color(if (n.good) .{ 0x28, 0x58, 0x38 } else .{ 0x60, 0x28, 0x28 }));
        self.fonts.drawText(n.text(), x + edge, y + padding, x1, color(.{ 0xFF, 0xFF, 0xFF }));
    }

    fn color(c: grid_view.Rgb) u32 {
        return 0xFF000000 | @as(u32, c[2]) << 16 | @as(u32, c[1]) << 8 | c[0];
    }

    // ---- 入力 ----

    fn handle(self: *App, chord: Chord) void {
        // 知らせは、答えた後も次のキーまで残す
        if (self.asking) |asking| return self.answer(asking, chord);
        if (self.notices.items.len > 0) {
            self.notices.clearRetainingCapacity();
            self.dirty = true;
        }
        if (self.confirming) |input| return self.confirm(input, chord);
        if (self.palette) |*p| return self.handlePalette(p, chord);
        if (self.picker) |*p| return self.handlePicker(p, chord);
        if (self.activeSettings()) |s| return self.handleSettings(s, chord);
        const pane = if (self.tabs.focused) |tab| tab.pane else null;
        const copying = if (self.tabs.focused) |tab| tab.copy != null and tab.input().topLine() == null else false;
        if (self.tabs.focused) |tab| if (!copying and self.compose(tab, chord)) return;
        // 欄に打っている間は、使わなかったキーもシェルへ送らない
        const editing = if (self.tabs.focused) |tab| tab.input().topLine() != null else false;
        const scrolled = if (pane) |p| p.top != null and self.tabs.focused.?.copy == null else false;
        for ([_]@import("action.zig").Context{ .copy_mode, .scrollback, .global }) |context| {
            if (context == .copy_mode and !copying) continue;
            if (context == .scrollback and !scrolled) continue;
            switch (self.config.keymap.get(context, chord) orelse continue) {
                .action => |action| return self.perform(action),
                .send_text => |text| return if (self.tabs.focused) |tab| self.sendText(tab, text),
                .none => return,
                .pass => break,
            }
        }
        if (!editing and !copying) if (pane) |p| p.sendKey(chord);
    }

    /// SKK か1行入力がキーを使ったら true
    fn compose(self: *App, tab: *Tab, chord: Chord) bool {
        const pane = tab.pane;
        const input = tab.input();
        // メモリが足りなければ、そのキーはなかったことにする
        const step = input.press(&self.config.keymap, chord) catch return true;
        self.dirty = true;
        if (tab.copy) |*c| c.update(pane);
        self.skk.schedule(glfw.glfwGetTime());
        if (step.commit.len > 0) pane.send(step.commit);
        // 未確定文字列と登録の欄はカーソルの位置に出るので、履歴から戻る
        if (step.next == .done and pane.top != null and pane.skk.busy()) pane.scrollTo(null);
        switch (step.next) {
            .pass => return false,
            .done => {},
            .shell => pane.sendKey(chord),
            .text => |text| pane.send(text),
            .action => |action| self.perform(action),
            .confirm_delete => self.confirming = input,
            .accept, .cancel => if (tab.rename == null) {
                if (tab.copy) |*c| {
                    if (step.next == .accept) c.accept(pane) else if (c.cancel(pane) == .close) tab.endCopy();
                }
                return true;
            } else {
                tab.endRename(self.gpa, step.next == .accept);
                self.updateTitle();
            },
        }
        return true;
    }

    fn sendText(self: *App, tab: *Tab, text: []const u8) void {
        if (!self.insertText(text)) {
            tab.endCopy();
            tab.pane.send(text);
        }
        self.dirty = true;
    }

    /// 答えるまで、ほかのキーは受けない
    fn confirm(self: *App, input: *Composer, chord: Chord) void {
        const binding = self.config.keymap.get(.confirm, chord) orelse return;
        if (binding != .action) return;
        switch (binding.action) {
            .@"confirm.yes" => {
                input.deleteCandidate() catch {};
                self.skk.schedule(glfw.glfwGetTime());
            },
            .@"confirm.no" => {},
            else => return,
        }
        self.confirming = null;
        self.dirty = true;
    }

    fn perform(self: *App, action: Action) void {
        if (action == .@"tab.new") return self.openBeside(null); // タブがなくても使える
        if (action == .@"settings.open") return self.toggleSettings();
        if (action == .@"palette.open") return self.togglePalette();
        if (action == .@"glyph.choose") return self.openPicker(.named);
        if (action == .@"glyph.four_corner") return self.openPicker(.four_corner);
        if (action == .@"colors.choose") return self.chooseScheme(null);
        if (action == .@"colors.choose_tab") return self.chooseScheme(self.tabs.focused orelse return);
        if (action == .@"app.update") return self.requestUpdate();
        if (action == .@"app.init") return self.initialize();
        const tab = self.tabs.focused orelse return;
        const pane = tab.pane;
        const page: i64 = @max(1, @as(i64, pane.grid.size.rows) - 1);
        switch (action) {
            .copy => {
                if (pane.selection != null) self.finishCopy(tab);
            },
            .paste => {
                const text = glfw.glfwGetClipboardString(self.window) orelse return;
                if (!self.insertText(std.mem.span(text))) {
                    tab.endCopy();
                    pane.paste(std.mem.span(text));
                }
                self.dirty = true;
            },
            .@"tab.rename" => {
                tab.beginRename(self.gpa);
                if (self.settings) |*s| s.active = false;
                self.dirty = true;
            },
            .@"copy_mode.open" => {
                if (tab.copy != null) tab.endCopy() else _ = tab.beginCopy(self.gpa);
                if (self.settings) |*s| s.active = false;
                self.dirty = true;
            },
            .@"copy_mode.toggle_hints" => self.toggleHints(),
            .@"tab.close" => self.closeTab(tab),
            .@"tab.next" => self.focusTab(self.tabs.beside(tab, .next)),
            .@"tab.previous" => self.focusTab(self.tabs.beside(tab, .previous)),
            .@"pane.split_right" => self.openBeside(.right),
            .@"pane.split_down" => self.openBeside(.down),
            .@"pane.close" => self.closeDock(tab.dock),
            .@"pane.focus_left" => self.focusToward(tab, .left),
            .@"pane.focus_right" => self.focusToward(tab, .right),
            .@"pane.focus_up" => self.focusToward(tab, .up),
            .@"pane.focus_down" => self.focusToward(tab, .down),
            .@"font.increase" => self.setFontSize(self.font_size + 1),
            .@"font.decrease" => self.setFontSize(self.font_size - 1),
            .@"font.reset" => self.setFontSize(@floatCast(self.config.font.size)),
            .@"scroll.line_up" => pane.scroll(-1),
            .@"scroll.line_down" => pane.scroll(1),
            .@"scroll.page_up" => pane.scroll(-page),
            .@"scroll.page_down" => pane.scroll(page),
            .@"scroll.top" => pane.scrollTo(0),
            .@"scroll.bottom" => pane.scrollTo(null),
            else => {
                // 残りは、コピーモードの操作だけ
                if (tab.copy == null and action.entersCopyMode()) {
                    const c = tab.beginCopy(self.gpa) orelse return;
                    if (action == .@"copy_mode.search_backward") c.openField(pane, true, true) else _ = c.perform(pane, action);
                    if (self.settings) |*s| s.active = false;
                } else if (tab.copy) |*c| switch (c.perform(pane, action)) {
                    .stay => {},
                    .copy => self.finishCopy(tab),
                    .open_url => if (url_mod.at(&pane.grid, self.gpa, c.cursor(pane).?)) |found| {
                        defer self.gpa.free(found.url);
                        self.openUrl(found.url);
                    } else {
                        c.notice = .no_url;
                    },
                    .close => tab.endCopy(),
                };
                self.dirty = true;
            },
        }
    }

    fn toggleHints(self: *App) void {
        self.copy_hints = !self.copy_hints;
        self.dirty = true;
    }

    /// 選んだものをクリップボードに入れて、コピーモードを出る
    fn finishCopy(self: *App, tab: *Tab) void {
        if (tab.pane.selectedText()) |text| {
            defer self.gpa.free(text);
            self.noticeCopy(tab, false, self.copy(text));
        }
        tab.endCopy();
        self.dirty = true;
    }

    fn focusToward(self: *App, tab: *const Tab, direction: tabs_mod.Direction) void {
        if (self.tabs.toward(tab, direction)) |found| self.focusTab(found);
    }

    fn noticeCopy(self: *App, tab: *const Tab, by_app: bool, result: copy_notice.Result) void {
        self.copy_notice = .init(result, by_app, glfw.glfwGetTime());
        self.copy_tab = tab.id;
        self.dirty = true;
    }

    fn copy(self: *App, text: []const u8) copy_notice.Result {
        // Windows の多くのアプリは、改行が CRLF であることを求める
        const newline = if (builtin.os.tag == .windows) "\r\n" else "\n";
        const size = std.mem.replacementSize(u8, text, "\n", newline);
        const buf = self.gpa.allocSentinel(u8, size, 0) catch return .failed;
        defer self.gpa.free(buf);
        _ = std.mem.replace(u8, text, "\n", newline, buf);
        _ = glfw.glfwGetError(null); // 前の誤りを消す
        glfw.glfwSetClipboardString(self.window, buf);
        return if (glfw.glfwGetError(null) == 0) .{ .done = text } else .failed;
    }

    // ---- マウス ----

    const Pointer = struct {
        /// 画面内に収めたセル
        cell: @import("../vt/core.zig").Pos,
        /// 履歴の中での、そのセルの位置
        place: Place,
        /// 上に外れていれば負、下に外れていれば正
        outside: i2,
    };

    /// マウスの位置（画素）
    fn mousePixel(self: *App) [2]f64 {
        var x, var y = self.mouse;
        // 座標の単位は、画素と違うことがある
        var ww: c_int = 0;
        var wh: c_int = 0;
        var fw: c_int = 0;
        var fh: c_int = 0;
        glfw.glfwGetWindowSize(self.window, &ww, &wh);
        glfw.glfwGetFramebufferSize(self.window, &fw, &fh);
        if (ww > 0 and wh > 0) {
            x *= @as(f64, @floatFromInt(fw)) / @as(f64, @floatFromInt(ww));
            y *= @as(f64, @floatFromInt(fh)) / @as(f64, @floatFromInt(wh));
        }
        return .{ x, y };
    }

    /// 枠の境目から離れて、タブの中身の上にあるときのタブ
    fn inside(self: *App) ?*Tab {
        if (self.overPanel()) return null;
        const x, const y = self.mousePixel();
        const tab = self.tabs.at(x, y) orelse return null;
        const a = tab.area;
        const inner: tabs_mod.Area = .{ .x = a.x + edge, .y = a.y + edge, .width = a.width - 2 * edge, .height = a.height - 2 * edge };
        return if (inner.contains(x, y)) tab else null;
    }

    /// マウスの操作を受けるタブ。ImGui がタブ名や境目の操作に使っていれば null
    fn underMouse(self: *App) ?*Tab {
        if (self.mouse_tab) |tab| return tab;
        if (im.im_mouse_taken() or self.overPanel()) return null;
        const x, const y = self.mousePixel();
        return self.tabs.at(x, y);
    }

    fn pointer(self: *App, tab: *const Tab) Pointer {
        const pane = tab.pane;
        const x, const y = self.mousePixel();
        const cols: f64 = @floatFromInt(pane.grid.size.cols);
        const rows: f64 = @floatFromInt(pane.grid.size.rows);
        const col = (x - tab.area.x - self.margin.left) / self.fonts.cell_width;
        const row = (y - tab.area.y - self.margin.top) / self.fonts.cell_height;
        const r: u16 = @intFromFloat(std.math.clamp(@floor(row), 0, rows - 1));
        const c: u16 = @intFromFloat(std.math.clamp(@floor(col), 0, cols - 1));
        return .{
            .cell = .{ .row = r, .col = c },
            .place = .{ .line = pane.visibleTop() + r, .col = c },
            .outside = if (row < 0) -1 else if (row >= rows) 1 else 0,
        };
    }

    /// 指している URL。受け取った側が解放する。アプリが付けたリンクは指すだけ、そのまま書かれた URL は Ctrl も要る。
    /// コピーモードでは、押すとカーソルが動くので、どちらにも Ctrl が要る。
    /// アプリがマウスを使っているときは、ほかの操作と同じく Shift も要る
    fn pointedUrl(self: *App, tab: *Tab) ?url_mod.Found {
        if (!self.mouse_inside or self.selecting or self.bar_grab != null or self.palette != null or self.picker != null or self.confirming != null or self.asking != null) return null;
        const mods = glfw.currentMods(self.window);
        if (tab != self.inside()) return null;
        if (!mods.ctrl and (tab.copy != null or !self.overLink(tab))) return null;
        if (!mods.shift and tab.copy == null and tab.pane.vt.modes().mouse != .none) return null;
        const at = self.pointer(tab);
        return if (at.outside == 0) url_mod.at(&tab.pane.grid, self.gpa, at.place) else null;
    }

    /// アプリが付けたリンクの上にいる
    fn overLink(self: *App, tab: *const Tab) bool {
        const at = self.pointer(tab);
        const line = tab.pane.grid.line(at.place.line) orelse return false;
        return at.outside == 0 and line.get(at.place.col).pen.link != 0;
    }

    fn openUrl(self: *App, url: []const u8) void {
        url_mod.open(self.gpa, self.io, url) catch |err| self.notice("URL を開けません: {s}: {s}", .{ url, @errorName(err) });
        self.dirty = true;
    }

    fn button(self: *App, which: mouse_encoder.Button, pressed: bool, mods: @import("keymap.zig").Mods) void {
        const tab = self.underMouse() orelse return;
        const pane = tab.pane;
        const at = self.pointer(tab);
        const event: mouse_encoder.Event = .{
            .kind = if (pressed) .press else .release,
            .button = which,
            .pos = at.cell,
            .shift = mods.shift,
            .alt = mods.alt,
            .ctrl = mods.ctrl,
        };
        if (!pressed) {
            if (pane.reported == which) {
                _ = pane.reportMouse(event);
                pane.reported = .none;
            }
            if (which == .left) {
                self.selecting = false;
                if (self.bar_grab != null) self.dirty = true;
                self.bar_grab = null;
                const clicked = self.link_pressed and self.drag_place == null and std.meta.eql(at.place, self.click_place);
                self.link_pressed = false;
                if (clicked) if (self.pointedUrl(tab)) |found| {
                    defer self.gpa.free(found.url);
                    self.openUrl(found.url);
                };
            }
            if (!self.selecting and pane.reported == .none) self.mouse_tab = null;
            return;
        }
        if (tab != self.tabs.focused) self.focusTab(tab);
        if (self.bar_grab != null) return;
        if (which == .left and !self.selecting) if (self.scrollbarOf(tab)) |bar| {
            const x, const y = self.mousePixel();
            if (bar.track.contains(x, y)) {
                self.mouse_tab = tab;
                self.bar_grab = bar.grab(y);
                return self.dragScrollbar();
            }
        };
        if (which == .left) if (tab.copy) |*c| {
            const x, const y = self.mousePixel();
            const buttons = tab.copy_buttons;
            if (buttons.kind.contains(x, y)) return c.cycle(pane);
            if (buttons.hints.contains(x, y)) return self.toggleHints();
            if (buttons.copy.contains(x, y)) return self.finishCopy(tab);
            if (buttons.cancel.contains(x, y)) return tab.endCopy();
        };
        if (which == .left and glfw.currentMods(self.window).ctrl) if (self.pointedUrl(tab)) |found| {
            defer self.gpa.free(found.url);
            return self.openUrl(found.url);
        };
        // Shift を押していれば、アプリがマウスを使っていても文字を選べる
        if (!mods.shift and !self.selecting and tab.copy == null and pane.reportMouse(event)) {
            pane.reported = which;
            self.mouse_tab = tab;
            return;
        }
        // 確認に答える前や、選んでいる途中では貼り付けない
        if (which == .middle and !self.selecting and self.confirming == null and self.asking == null) return self.perform(.paste);
        if (which != .left) return;
        const now = glfw.glfwGetTime();
        const here = at.place;
        const again = now - self.click_time < multi_click and std.meta.eql(here, self.click_place);
        self.clicks = if (again) self.clicks % 3 + 1 else 1;
        self.click_time = now;
        self.click_place = here;
        self.selecting = true;
        self.mouse_tab = tab;
        self.drag_place = null;
        if (self.clicks == 1) {
            // 普段なら、引き始めるまで選ばない
            const c = if (tab.copy) |*c| c else {
                self.link_pressed = self.overLink(tab);
                return;
            };
            c.setSelect(pane, .none);
            return c.moveTo(pane, here);
        }
        const c = tab.beginCopy(self.gpa) orelse return;
        if (self.clicks == 2) c.dragWord(pane, here, here) else c.selectLine(pane, here);
    }

    /// 出ているスクロールバー。つかんでいる間は、最新の行まで引いても消さない
    fn scrollbarOf(self: *const App, tab: *const Tab) ?scrollbar.Bar {
        const grabbed = self.bar_grab != null and self.mouse_tab == tab;
        if (tab.copy == null and tab.pane.top == null and !grabbed) return null;
        return .of(tab.pane, tab.area, self.fonts.cell_height);
    }

    fn dragScrollbar(self: *App) void {
        const tab = self.mouse_tab orelse return;
        const bar = self.scrollbarOf(tab) orelse return;
        _, const y = self.mousePixel();
        const pane = tab.pane;
        const to = pane.grid.oldest() + bar.above(y, self.bar_grab orelse return);
        const lines = @as(i64, @intCast(to)) - @as(i64, @intCast(pane.visibleTop()));
        if (lines == 0) return;
        // コピーモードでは、カーソルも見えている範囲に収める
        if (tab.copy) |*c| c.scroll(pane, lines) else pane.scroll(lines);
    }

    /// 押したまま動かしている間、選択を伸ばす。端の外なら画面を送る
    fn dragSelection(self: *App) void {
        const tab = self.mouse_tab orelse return;
        const pane = tab.pane;
        // 引いている途中でコピーモードを出たら、選び直さない
        if (tab.copy == null and self.drag_place != null) return;
        const now = glfw.glfwGetTime();
        const outside = self.pointer(tab).outside;
        if (outside != 0 and now - self.scroll_time >= autoscroll) {
            self.scroll_time = now;
            pane.scroll(outside);
        }
        const here = self.pointer(tab).place;
        // 押しただけで動かしていなければ、選ばない
        if (std.meta.eql(here, self.drag_place orelse self.click_place)) return;
        self.drag_place = here;
        const c = tab.beginCopy(self.gpa) orelse return;
        if (self.clicks == 2) c.dragWord(pane, self.click_place, here) else c.drag(pane, self.click_place, here);
    }

    // ---- GLFW からの通知 ----

    fn from(window: *glfw.Window) *App {
        return @ptrCast(@alignCast(glfw.glfwGetWindowUserPointer(window).?));
    }

    fn onKey(window: *glfw.Window, key: c_int, scancode: c_int, action: c_int, mods: c_int) callconv(.c) void {
        const self = from(window);
        // Ctrl と Shift で、URL の見せ方が変わる
        if (key >= 340 and key <= 345) self.dirty = true;
        if (action == glfw.release) return;
        self.router.key(self.gpa, glfw.keyOf(key, scancode, mods), glfw.modsOf(mods));
    }

    fn onChar(window: *glfw.Window, c: c_uint) callconv(.c) void {
        const self = from(window);
        self.router.char(self.gpa, std.math.cast(u21, c) orelse return);
    }

    fn onEnter(window: *glfw.Window, entered: c_int) callconv(.c) void {
        im.im_mouse_enter(window, entered);
        from(window).mouse_inside = entered != 0;
        from(window).unsettle();
    }

    fn onButton(window: *glfw.Window, which: c_int, action: c_int, mods: c_int) callconv(.c) void {
        const name: mouse_encoder.Button = switch (which) {
            0 => .left,
            1 => .right,
            2 => .middle,
            else => return,
        };
        const self = from(window);
        im.im_mouse_button(window, which, action, mods);
        if (action != glfw.release) if (self.palette != null) {
            // 外を押したら閉じるだけにする
            if (!self.overPanel()) return self.closePalette();
        } else if (self.picker != null) {
            if (!self.overPanel()) return self.closePicker();
        } else if (self.settings) |*s| {
            s.active = self.overPanel();
        };
        self.unsettle();
        self.button(name, action != glfw.release, glfw.modsOf(mods));
    }

    fn onCursorPos(window: *glfw.Window, x: f64, y: f64) callconv(.c) void {
        const self = from(window);
        const before = self.inside();
        self.mouse = .{ x, y };
        const px, const py = self.mousePixel();
        im.im_mouse_pos(window, px, py);
        self.mouse_inside = true;
        if (self.pointing or glfw.currentMods(window).ctrl or (if (self.inside()) |tab| self.overLink(tab) else false)) self.dirty = true;
        // 1つのタブの上で動く間は、ImGui の表示は変わらない
        if (before == null or before != self.inside() or im.im_mouse_taken()) self.unsettle();
        if (self.bar_grab != null) return self.dragScrollbar();
        const tab = self.underMouse() orelse return;
        const pane = tab.pane;
        if (self.selecting) return; // ループが dragSelection を呼ぶ
        const mode = if (tab.copy != null) .none else pane.vt.modes().mouse;
        if (mode == .none or mode == .click) return;
        const mods = glfw.currentMods(window);
        if (mods.shift and pane.reported == .none) return;
        _ = pane.reportMouse(.{
            .kind = .move,
            .button = pane.reported,
            .pos = self.pointer(tab).cell,
            .shift = mods.shift,
            .alt = mods.alt,
            .ctrl = mods.ctrl,
        });
    }

    fn onScroll(window: *glfw.Window, x: f64, y: f64) callconv(.c) void {
        const self = from(window);
        const tab = self.underMouse() orelse {
            // タブが多いとき、並びを送る
            im.im_mouse_wheel(window, x, y);
            return self.unsettle();
        };
        const pane = tab.pane;
        // タッチパッドは1行に満たない量で届く
        self.wheel_rest = std.math.clamp(self.wheel_rest + y * wheel_lines, -1000, 1000);
        const lines = @trunc(self.wheel_rest);
        self.wheel_rest -= lines;
        if (lines == 0) return;
        const mods = glfw.currentMods(window);
        if (tab.copy) |*c| return c.scroll(pane, -@as(i64, @intFromFloat(lines)));
        if (!mods.shift and pane.vt.modes().mouse != .none) {
            const event: mouse_encoder.Event = .{
                .kind = .press,
                .button = if (lines > 0) .wheel_up else .wheel_down,
                .pos = self.pointer(tab).cell,
                .alt = mods.alt,
                .ctrl = mods.ctrl,
            };
            // 送る行数はアプリが決めるので、1回転を1回と数える
            for (0..@intFromFloat(@max(1, @abs(lines) / wheel_lines))) |_| _ = pane.reportMouse(event);
            return;
        }
        pane.wheel(@intFromFloat(lines));
    }

    fn onFocus(window: *glfw.Window, value: c_int) callconv(.c) void {
        const self = from(window);
        self.focused = value != 0;
        im.im_window_focus(window, value);
        self.unsettle();
        if (self.tabs.focused) |tab| tab.pane.setFocus(self.focused);
    }

    fn onSize(window: *glfw.Window, _: c_int, _: c_int) callconv(.c) void {
        from(window).rememberSize();
        from(window).unsettle();
    }

    fn onScale(window: *glfw.Window, _: f32, _: f32) callconv(.c) void {
        from(window).applyFontSize();
    }

    /// 枠をつかんでいる間、OS はイベント待ちから戻らない。その間もここで描く
    fn onRefresh(window: *glfw.Window) callconv(.c) void {
        const self = from(window);
        self.dirty = true;
        _ = self.pump();
        self.frame();
    }
};

/// 前より小さい画面で開いたときに、はみ出さないようにする
fn fitToScreen(window: *glfw.Window) void {
    const handle = glfwGetWin32Window(window);
    const nearest = 2;
    var info: MonitorInfo = undefined;
    info.size = @sizeOf(MonitorInfo);
    var now: window_size.Rect = undefined;
    if (GetMonitorInfoW(MonitorFromWindow(handle, nearest), &info) == 0 or GetWindowRect(handle, &now) == 0) return;
    const to = window_size.fit(now, info.work);
    if (std.meta.eql(now, to)) return;
    const no_order_or_focus = 0x0004 | 0x0010;
    _ = SetWindowPos(handle, null, to.left, to.top, to.right - to.left, to.bottom - to.top, no_order_or_focus);
}

const MonitorInfo = extern struct { size: u32, monitor: window_size.Rect, work: window_size.Rect, flags: u32 };
extern "user32" fn MonitorFromWindow(window: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn GetMonitorInfoW(monitor: ?*anyopaque, info: *MonitorInfo) callconv(.winapi) c_int;
extern "user32" fn GetWindowRect(window: ?*anyopaque, rect: *window_size.Rect) callconv(.winapi) c_int;
extern "user32" fn SetWindowPos(window: ?*anyopaque, after: ?*anyopaque, x: c_int, y: c_int, w: c_int, h: c_int, flags: u32) callconv(.winapi) c_int;
extern fn glfwGetWin32Window(window: *glfw.Window) ?*anyopaque;
extern "imm32" fn ImmAssociateContext(window: ?*anyopaque, context: ?*anyopaque) callconv(.winapi) ?*anyopaque;
