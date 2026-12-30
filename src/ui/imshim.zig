//! imshim.h と同じ宣言。

const glfw = @import("glfw.zig");

pub extern fn im_init(window: *glfw.Window) bool;
pub extern fn im_shutdown() void;
pub extern fn im_new_frame() void;
pub extern fn im_render() void;
pub extern fn im_font_add(data: [*]const u8, size: c_int, index: u32, into: c_int) c_int;
pub extern fn im_font_add_color(data: [*]const u8, size: c_int, index: u32) c_int;
pub extern fn im_font_remove(font: c_int) void;
pub extern fn im_font_has(font: c_int, c: u32) bool;
pub extern fn im_font_ui(font: c_int, size: f32) void;
pub extern fn im_font_ascent(font: c_int, size: f32) f32;
pub extern fn im_font_descent(font: c_int, size: f32) f32;
pub extern fn im_font_advance(font: c_int, size: f32, c: u32) f32;

pub const Tab = extern struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    visible: bool,
    focused: bool,
    close: bool,
    dock: u32,
    order: c_int,
};
pub extern fn im_dock_begin() void;
pub extern fn im_tab_place(tab: c_int, target: c_int, split: c_int) void;
pub extern fn im_tab_focus(tab: c_int) void;
pub const TabLook = extern struct { text: u32, back: u32, front: u32, line: u32 };
pub extern fn im_tab_begin(tab: c_int, name: [*:0]const u8, look: ?*const TabLook, out: *Tab) void;
pub extern fn im_tab_end() void;
pub extern fn im_label_begin(tab: c_int, out: *Area) bool;
pub extern fn im_label_end() void;
pub extern fn im_canvas_begin() void;
pub extern fn im_canvas_end() void;
pub extern fn im_tab_remove(tab: c_int) void;
pub extern fn im_layout_save(size: *usize) [*]const u8;
pub extern fn im_layout_load(text: [*]const u8, size: usize) void;
pub extern fn im_hand() void;
pub extern fn im_draw_front() void;

pub const Area = extern struct { x: f32 = 0, y: f32 = 0, width: f32 = 0, height: f32 = 0 };
pub extern fn im_panel_begin(title: [*:0]const u8, width: f32, height: f32, y: f32, out: *Area) bool;
pub extern fn im_side_begin(title: [*:0]const u8, width: f32, out: *Area) void;
pub extern fn im_panel_end() void;
pub extern fn im_scroll_begin(footer: f32) void;
pub extern fn im_scroll_end() void;
pub extern fn im_heading(text: [*:0]const u8) void;
pub extern fn im_row_begin(id: c_int, selected: bool, reveal: bool) void;
pub extern fn im_row_end() void;
pub extern fn im_column(x: f32) void;
pub extern fn im_text(text: [*]const u8, size: usize, color: u32) void;
pub extern fn im_button(name: [*:0]const u8) bool;
pub extern fn im_check(on: bool) bool;
pub extern fn im_choice(name: [*:0]const u8, on: bool) bool;
pub extern fn im_swatch(color: u32, width: f32) void;
pub extern fn im_field(text: [*]const u8, size: usize, color: u32, width: f32, plain: bool, out: *Area) bool;

pub extern fn im_mouse_pos(window: *glfw.Window, x: f64, y: f64) void;
pub extern fn im_mouse_enter(window: *glfw.Window, entered: c_int) void;
pub extern fn im_mouse_button(window: *glfw.Window, button: c_int, action: c_int, mods: c_int) void;
pub extern fn im_mouse_wheel(window: *glfw.Window, x: f64, y: f64) void;
pub extern fn im_window_focus(window: *glfw.Window, focused: c_int) void;
pub extern fn im_mouse_taken() bool;

pub extern fn im_rect(x0: f32, y0: f32, x1: f32, y1: f32, color: u32) void;
pub extern fn im_texture_create(width: c_int, height: c_int, pixels: [*]const u8) u32;
pub extern fn im_texture_destroy(texture: u32) void;
pub extern fn im_image(texture: u32, x0: f32, y0: f32, x1: f32, y1: f32, tu0: f32, tv0: f32, tu1: f32, tv1: f32) void;
pub extern fn im_glyph_box(font: c_int, size: f32, c: u32, x0: *f32, y0: *f32, x1: *f32, y1: *f32) void;
pub extern fn im_glyph(font: c_int, size: f32, x: f32, y: f32, color: u32, c: u32) void;
pub extern fn im_glyph_slanted(font: c_int, size: f32, x: f32, y: f32, color: u32, c: u32, slant: f32, pivot: f32) void;
