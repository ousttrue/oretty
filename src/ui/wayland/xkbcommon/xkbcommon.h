// libxkbcommon のうち、GLFW の Wayland 版が使うものだけの宣言。
// 関数は GLFW が実行時に libxkbcommon.so.0 から探すので、ここでは型と値だけを書く。
#pragma once
#include <stddef.h>
#include <stdint.h>

struct xkb_context;
struct xkb_keymap;
struct xkb_state;

typedef uint32_t xkb_keycode_t;
typedef uint32_t xkb_keysym_t;
typedef uint32_t xkb_layout_index_t;
typedef uint32_t xkb_level_index_t;
typedef uint32_t xkb_mod_index_t;
typedef uint32_t xkb_mod_mask_t;

#define XKB_KEY_NoSymbol 0
#define XKB_LAYOUT_INVALID 0xffffffffu

enum xkb_context_flags { XKB_CONTEXT_NO_FLAGS = 0 };
enum xkb_keymap_format { XKB_KEYMAP_FORMAT_TEXT_V1 = 1 };
enum xkb_keymap_compile_flags { XKB_KEYMAP_COMPILE_NO_FLAGS = 0 };
enum xkb_state_component { XKB_STATE_MODS_EFFECTIVE = 1 << 3 };
