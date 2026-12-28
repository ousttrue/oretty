//! imshim.h と同じ宣言。

const glfw = @import("glfw.zig");

pub extern fn im_init(window: *glfw.Window) bool;
pub extern fn im_shutdown() void;
pub extern fn im_new_frame() void;
pub extern fn im_render() void;
pub extern fn im_font_add(data: [*]const u8, size: c_int, index: u32) c_int;
pub extern fn im_font_remove(font: c_int) void;
pub extern fn im_font_has(font: c_int, c: u32) bool;
pub extern fn im_font_ascent(font: c_int, size: f32) f32;
pub extern fn im_font_descent(font: c_int, size: f32) f32;
pub extern fn im_font_advance(font: c_int, size: f32, c: u32) f32;
pub extern fn im_rect(x0: f32, y0: f32, x1: f32, y1: f32, color: u32) void;
pub extern fn im_texture_create(width: c_int, height: c_int, pixels: [*]const u8) u32;
pub extern fn im_texture_destroy(texture: u32) void;
pub extern fn im_image(texture: u32, x0: f32, y0: f32, x1: f32, y1: f32, tu0: f32, tv0: f32, tu1: f32, tv1: f32) void;
pub extern fn im_glyph(font: c_int, size: f32, x: f32, y: f32, color: u32, c: u32) void;
