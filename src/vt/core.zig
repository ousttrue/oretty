//! VT コアの境界。バイト列を受け取り、画面に起きた変化を通知する。画面の中身は持たない。
//!
//! 通知する位置と範囲は、必ず画面内に収まっている。

const std = @import("std");
const Palette = @import("palette.zig").Palette;
const Rgb = @import("palette.zig").Rgb;
const Allocator = std.mem.Allocator;
const Parser = @import("parser.zig").Parser;
const State = @import("state.zig").State;

/// 桁数と行数の上限
pub const max_size = 4096;

pub const Size = struct { cols: u16, rows: u16 };

pub const Pos = struct { row: u16 = 0, col: u16 = 0 };

/// bottom と right は範囲に含まない。空の範囲は通知しない
pub const Rect = struct { top: u16, left: u16, bottom: u16, right: u16 };

pub const Color = union(enum) {
    default,
    indexed: u8,
    rgb: [3]u8,
};

pub const Underline = enum { none, single, double, curly, dotted, dashed };

pub const Pen = struct {
    fg: Color = .default,
    bg: Color = .default,
    underline_color: Color = .default,
    underline: Underline = .none,
    bold: bool = false,
    faint: bool = false,
    italic: bool = false,
    blink: bool = false,
    reverse: bool = false,
    conceal: bool = false,
    strike: bool = false,
    overline: bool = false,
    /// selective の消去で残る（DECSCA）
    protected: bool = false,
    /// 開けるリンク（links.zig）の番号。0 はなし
    link: u16 = 0,
};

pub const CursorShape = enum { block, underline, bar };

pub const Prop = union(enum) {
    /// 正しい UTF-8。`##` や方向制御文字は残っているので、表示する側で除く
    title: []const u8,
    /// 今の題名を積む（CSI 22 t）
    title_push,
    /// 最後に積んだ題名に戻す（CSI 23 t）
    title_pop,
    /// true にした直後には、画面全体の erase が続く
    alt_screen: bool,
    /// 画面全体の白黒反転
    reverse: bool,
    cursor_visible: bool,
    cursor_blink: bool,
    /// null は利用者の設定に従う
    cursor_shape: ?CursorShape,
};

/// 通常画面のカーソル。中身がどこへ移るかは、画面を持つ側しか知らない
pub const Reflowed = struct {
    /// 変える前の位置で届く。並べ直したら、新しい位置を書く
    pos: Pos,
    /// 行末に文字を置いた直後で、次の文字は折り返す
    pending_wrap: bool,
    /// DECSC で保存した位置
    saved: Pos,
    /// 並べ直したら true にする
    done: bool = false,
};

/// シェルが知らせる、行の役割（OSC 133）
pub const PromptPart = enum {
    /// プロンプトの始まり
    prompt,
    /// ここからコマンドを打つ
    input,
    /// ここからコマンドの出力
    output,
};

/// 届いたままの作業フォルダ。中身は調べていない
pub const Reported = union(enum) {
    /// OSC 7。`file://ホスト名/パス`
    url: []const u8,
    /// OSC 9;9。Windows のパス。`"` で囲まれていることがある
    path: []const u8,
};

/// スライスは呼び出しの間だけ有効
pub const Event = union(enum) {
    /// 文字を1つ置く。結合文字が後から届くと、同じ位置にもう一度送る
    put: struct { pos: Pos, text: []const u21, width: u2 },
    /// この行の続きが次の行にあるか。折り返したら true、改行したら false で届く
    wrap: struct { row: u16, on: bool },
    /// 範囲の中身を上と左へ動かす。負なら下と右。空いた所は今の背景色で消す
    scroll: struct { rect: Rect, up: i32 = 0, left: i32 = 0 },
    /// 今の背景色で消す。selective なら protected の文字を残す
    erase: struct { rect: Rect, selective: bool = false },
    clear_scrollback,
    /// 以降の put、scroll、erase に使う属性
    pen: Pen,
    prop: Prop,
    bell,
    /// PTY へ返す
    reply: []const u8,
    /// クリップボードに入れてほしい文字。Base64 のまま届き、正しいとは限らない
    clipboard: []const u8,
    /// クリップボードに入れてほしい文字が届いたが、長すぎて捨てた
    clipboard_too_long,
    /// シェルの作業フォルダ
    cwd: Reported,
    /// この行からの役割
    mark: struct { row: u16, part: PromptPart },
    /// この後の文字に付けるリンク。届くのは開いてよい URL だけ。画面を持つ側が、番号を id に書く
    link: struct { url: []const u8, id: *u16 },
    /// 大きさを変える。行を減らすときは、先に各画面を up 行だけ上へ送る。
    /// 通常画面は、代わりに中身を並べ直し、移った位置を cursor に書いてもよい
    resize: struct { size: Size, up_primary: u16, up_alternate: u16, cursor: *Reflowed },
};

pub const Sink = struct {
    context: *anyopaque,
    send: *const fn (context: *anyopaque, event: Event) void,
};

/// 画像を出す場所の目印に使う文字（gfx/placeholder.zig）
pub const image_placeholder: u21 = 0x10EEEE;

pub const Mouse = enum { none, click, drag, motion };

/// キーやマウスの変換と表示が参照する
pub const Modes = struct {
    app_cursor: bool = false,
    app_keypad: bool = false,
    bracketed_paste: bool = false,
    mouse: Mouse = .none,
    mouse_sgr: bool = false,
    focus_report: bool = false,
    /// 代替画面では、ホイールを矢印キーとして送る
    alternate_scroll: bool = true,
    newline: bool = false,
    insert: bool = false,
    autowrap: bool = true,
    origin: bool = false,
    alt_screen: bool = false,
    /// Kitty キーボードの「あいまいさをなくす」形式で送る
    kitty_keys: bool = false,
    /// ConPTY が頼んでくる Win32 の形式（モード 9001）を受け付ける。使うのは、従来の形式では区別できないキーだけ
    win32_keys: bool = false,
    reverse: bool = false,
    cursor_visible: bool = true,
    cursor_blink: bool = true,
    /// 描き直しの途中。終わるまで見せないでほしい
    synchronized: bool = false,
};

pub const Options = struct {
    size: Size,
    width: @import("width.zig").Fn = @import("width.zig").narrow,
    /// 行頭に幅 0 の文字が来たら、空白に重ねて1セル進める。ConPTY に合わせるためのもの
    lone_mark_cell: bool = false,
};

pub const VtCore = struct {
    parser: Parser,
    state: State,

    pub fn init(gpa: Allocator, options: Options, sink: Sink) VtCore {
        return .{ .parser = .init(gpa), .state = .init(options, sink) };
    }

    pub fn deinit(self: *VtCore) void {
        self.parser.deinit();
        self.* = undefined;
    }

    pub fn write(self: *VtCore, bytes: []const u8) void {
        self.parser.feed(bytes, &self.state);
    }

    pub fn resize(self: *VtCore, size: Size) void {
        self.state.resize(size);
    }

    pub fn modes(self: *const VtCore) Modes {
        return self.state.modes;
    }

    pub fn cursor(self: *const VtCore) Pos {
        return self.state.cursor;
    }

    /// 1セルの画素数。画像を出すアプリの問い合わせに使う
    pub fn setCellPixels(self: *VtCore, width: u16, height: u16) void {
        self.state.cell_pixels = .{ width, height };
    }

    /// 設定の配色。アプリが変えた色は、そのまま残る
    pub fn setDefaultColors(self: *VtCore, fg: Rgb, bg: Rgb, ansi: [16]Rgb) void {
        const p = &self.state.palette;
        p.default_fg = fg;
        p.default_bg = bg;
        p.ansi = ansi;
    }

    /// 今の色。アプリが変えることがある。変化は通知しない
    pub fn palette(self: *const VtCore) *const Palette {
        return &self.state.palette;
    }
};
