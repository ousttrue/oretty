// xkbcommon.h と同じく、GLFW が使うものだけの宣言。
#pragma once
#include "xkbcommon.h"

struct xkb_compose_table;
struct xkb_compose_state;

enum xkb_compose_compile_flags { XKB_COMPOSE_COMPILE_NO_FLAGS = 0 };
enum xkb_compose_state_flags { XKB_COMPOSE_STATE_NO_FLAGS = 0 };
enum xkb_compose_status {
    XKB_COMPOSE_NOTHING,
    XKB_COMPOSE_COMPOSING,
    XKB_COMPOSE_COMPOSED,
    XKB_COMPOSE_CANCELLED,
};
enum xkb_compose_feed_result { XKB_COMPOSE_FEED_IGNORED, XKB_COMPOSE_FEED_ACCEPTED };
