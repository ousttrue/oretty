//! 同梱の ConPTY で動かすテストの入口。ConPTY で結果が変わるのは、本物のシェルを動かすものだけ。

test {
    _ = @import("pty/pty_test.zig");
}
