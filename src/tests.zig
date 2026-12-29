//! 単体テストの入口。テストを持つファイルを足したら、ここに並べる。

test {
    _ = @import("app/action.zig");
    _ = @import("app/clock.zig");
    _ = @import("app/composer.zig");
    _ = @import("app/config.zig");
    _ = @import("app/input_router.zig");
    _ = @import("app/keymap.zig");
    _ = @import("app/line_edit.zig");
    _ = @import("app/selection.zig");
    _ = @import("app/setup.zig");
    _ = @import("app/skk.zig");
    _ = @import("app/tabs.zig");
    _ = @import("app/toml.zig");
    _ = @import("app/watcher.zig");
    _ = @import("font/bitmap_glyphs.zig");
    _ = @import("font/color_glyphs.zig");
    _ = @import("font/font_file.zig");
    if (@import("builtin").os.tag == .windows) _ = @import("font/locate_windows.zig");
    if (@import("builtin").os.tag == .linux) _ = @import("font/locate_linux.zig");
    _ = @import("gfx/kitty_test.zig");
    _ = @import("gfx/placeholder.zig");
    _ = @import("gfx/png.zig");
    _ = @import("gfx/png_test.zig");
    _ = @import("pty/command.zig");
    _ = @import("pty/pty_test.zig");
    _ = @import("skk/char_code.zig");
    _ = @import("skk/date.zig");
    _ = @import("skk/dict.zig");
    _ = @import("skk/dictionaries.zig");
    _ = @import("skk/encoding.zig");
    _ = @import("skk/engine.zig");
    _ = @import("skk/kana.zig");
    _ = @import("skk/number.zig");
    _ = @import("skk/romaji.zig");
    _ = @import("skk/user_dict.zig");
    _ = @import("ui/box_drawing.zig");
    _ = @import("ui/grid_view.zig");
    _ = @import("ui/skk_view.zig");
    _ = @import("vt/grid_test.zig");
    _ = @import("vt/key_encoder.zig");
    _ = @import("vt/mouse_encoder.zig");
    _ = @import("vt/parser.zig");
    _ = @import("vt/reflow_test.zig");
    _ = @import("vt/splitter.zig");
    _ = @import("vt/state_test.zig");
    _ = @import("vt/width.zig");
}
