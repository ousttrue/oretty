//! キーに割り当てられる操作と、キーを探す場面（文脈）の一覧。
//! タグ名がそのまま設定ファイルでの名前になる。

const std = @import("std");

/// キーに反応する場面。上から順に探す（`skk.*` はそのときの状態に合う1つだけ）。
pub const Context = enum {
    confirm,
    @"skk.ascii",
    @"skk.zenkaku",
    @"skk.abbrev",
    /// かなモードの■
    @"skk.kana",
    /// ▽
    @"skk.midashi",
    /// ▼
    @"skk.henkan",
    /// 候補一覧
    @"skk.list",
    line_edit,
    /// 設定画面
    settings,
    /// コマンドパレット
    palette,
    /// パレットで、割り当てるキーを待っている間
    key_capture,
    /// コピーモード
    copy_mode,
    scrollback,
    global,
};

pub const Action = enum {
    copy,
    paste,
    /// 文字列を伴う。設定では `{ action = "send_text", text = "..." }` と書く
    send_text,

    @"tab.new",
    @"tab.close",
    @"tab.next",
    @"tab.previous",
    @"tab.rename",

    @"pane.split_right",
    @"pane.split_down",
    @"pane.close",
    @"pane.focus_left",
    @"pane.focus_right",
    @"pane.focus_up",
    @"pane.focus_down",

    @"font.increase",
    @"font.decrease",
    @"font.reset",

    @"scroll.line_up",
    @"scroll.line_down",
    @"scroll.page_up",
    @"scroll.page_down",
    @"scroll.top",
    @"scroll.bottom",

    @"copy_mode.open",
    @"copy_mode.close",
    @"copy_mode.cancel",
    @"copy_mode.copy",
    @"copy_mode.left",
    @"copy_mode.down",
    @"copy_mode.up",
    @"copy_mode.right",
    @"copy_mode.next_word",
    @"copy_mode.previous_word",
    @"copy_mode.word_end",
    @"copy_mode.line_start",
    @"copy_mode.first_char",
    @"copy_mode.line_end",
    @"copy_mode.top",
    @"copy_mode.bottom",
    @"copy_mode.screen_top",
    @"copy_mode.screen_middle",
    @"copy_mode.screen_bottom",
    @"copy_mode.half_page_up",
    @"copy_mode.half_page_down",
    @"copy_mode.page_up",
    @"copy_mode.page_down",
    @"copy_mode.scroll_up",
    @"copy_mode.scroll_down",
    @"copy_mode.select",
    @"copy_mode.select_line",
    @"copy_mode.select_block",
    @"copy_mode.other_end",
    @"copy_mode.search_backward",
    @"copy_mode.search_forward",
    @"copy_mode.search_next",
    @"copy_mode.search_previous",
    @"copy_mode.previous_prompt",
    @"copy_mode.next_prompt",
    @"copy_mode.select_output",
    @"copy_mode.open_url",
    @"copy_mode.toggle_hints",

    @"app.update",
    @"app.init",
    @"colors.choose",
    @"colors.choose_tab",

    @"glyph.choose",
    @"glyph.four_corner",

    @"palette.open",
    @"palette.up",
    @"palette.down",
    @"palette.assign_key",
    @"palette.close",

    @"key_capture.cancel",
    @"key_capture.clear",

    @"settings.open",
    @"settings.close",
    @"settings.up",
    @"settings.down",
    @"settings.decrease",
    @"settings.increase",
    @"settings.edit",
    @"settings.reset",

    @"confirm.yes",
    @"confirm.no",

    @"line_edit.accept",
    @"line_edit.cancel",
    @"line_edit.left",
    @"line_edit.right",
    @"line_edit.home",
    @"line_edit.end",
    @"line_edit.delete_left",
    @"line_edit.delete_right",
    @"line_edit.kill_to_start",
    @"line_edit.kill_to_end",

    @"skk.toggle",
    @"skk.kakutei",
    @"skk.enter",
    @"skk.cancel",
    @"skk.backspace",
    @"skk.ascii_mode",
    @"skk.zenkaku_mode",
    @"skk.abbrev_mode",
    @"skk.toggle_kana",
    @"skk.toggle_halfwidth_kana",
    @"skk.toggle_zenkaku",
    @"skk.kakutei_zenkaku",
    @"skk.set_henkan_point",
    @"skk.start_henkan",
    @"skk.affix",
    @"skk.complete",
    @"skk.complete_and_henkan",
    @"skk.next_completion",
    @"skk.previous_completion",
    @"skk.next_candidate",
    @"skk.previous_candidate",
    @"skk.delete_candidate",
    @"skk.next_page",
    @"skk.previous_page",
    @"skk.register_word",
    @"skk.toggle_annotation",
    @"skk.insert_date",
    @"skk.input_by_code",

    pub fn description(self: Action) []const u8 {
        return switch (self) {
            .copy => "選択範囲をコピーし、コピーモードを出る",
            .paste => "貼り付け",
            .send_text => "text の文字列をシェルへ送る",
            .@"tab.new" => "新しいタブ",
            .@"tab.close" => "タブを閉じる",
            .@"tab.next" => "同じ枠の次のタブ",
            .@"tab.previous" => "同じ枠の前のタブ",
            .@"tab.rename" => "タブ名を変える",
            .@"pane.split_right" => "枠を分け、右に新しいタブを開く",
            .@"pane.split_down" => "枠を分け、下に新しいタブを開く",
            .@"pane.close" => "枠を、中のタブごと閉じる",
            .@"pane.focus_left" => "左の枠へ",
            .@"pane.focus_right" => "右の枠へ",
            .@"pane.focus_up" => "上の枠へ",
            .@"pane.focus_down" => "下の枠へ",
            .@"font.increase" => "文字を大きく",
            .@"font.decrease" => "文字を小さく",
            .@"font.reset" => "文字の大きさを戻す",
            .@"scroll.line_up" => "履歴を1行戻る",
            .@"scroll.line_down" => "履歴を1行進む",
            .@"scroll.page_up" => "履歴を1画面戻る",
            .@"scroll.page_down" => "履歴を1画面進む",
            .@"scroll.top" => "履歴の先頭へ",
            .@"scroll.bottom" => "履歴を抜けて最新の行へ",
            .@"copy_mode.open" => "コピーモードに入る。入っていれば出る",
            .@"copy_mode.close" => "出て、最新の行へ戻る",
            .@"copy_mode.cancel" => "選択を外す。なければ出る",
            .@"copy_mode.copy" => "選んだものをコピーして出る",
            .@"copy_mode.left" => "左へ",
            .@"copy_mode.down" => "下へ",
            .@"copy_mode.up" => "上へ",
            .@"copy_mode.right" => "右へ",
            .@"copy_mode.next_word" => "次の単語へ",
            .@"copy_mode.previous_word" => "前の単語へ",
            .@"copy_mode.word_end" => "単語の終わりへ",
            .@"copy_mode.line_start" => "行の先頭へ",
            .@"copy_mode.first_char" => "行の最初の文字へ",
            .@"copy_mode.line_end" => "行末へ",
            .@"copy_mode.top" => "履歴の先頭へ",
            .@"copy_mode.bottom" => "最後の行へ",
            .@"copy_mode.screen_top" => "見えている一番上の行へ",
            .@"copy_mode.screen_middle" => "見えている真ん中の行へ",
            .@"copy_mode.screen_bottom" => "見えている一番下の行へ",
            .@"copy_mode.half_page_up" => "半画面戻る",
            .@"copy_mode.half_page_down" => "半画面進む",
            .@"copy_mode.page_up" => "1画面戻る",
            .@"copy_mode.page_down" => "1画面進む",
            .@"copy_mode.scroll_up" => "画面だけを1行戻す",
            .@"copy_mode.scroll_down" => "画面だけを1行進める",
            .@"copy_mode.select" => "文字の選択を始める、やめる",
            .@"copy_mode.select_line" => "行の選択を始める、やめる",
            .@"copy_mode.select_block" => "矩形の選択を始める、やめる",
            .@"copy_mode.other_end" => "選択の反対の端へ",
            .@"copy_mode.search_backward" => "画面と履歴を、古いほうへ検索する",
            .@"copy_mode.search_forward" => "新しいほうへ検索する",
            .@"copy_mode.search_next" => "同じ向きの次へ",
            .@"copy_mode.search_previous" => "逆向きの次へ",
            .@"copy_mode.previous_prompt" => "前のプロンプトへ",
            .@"copy_mode.next_prompt" => "次のプロンプトへ",
            .@"copy_mode.select_output" => "直前のコマンドの出力を選ぶ",
            .@"copy_mode.open_url" => "カーソルの所の URL を開く",
            .@"copy_mode.toggle_hints" => "キーの一覧を出す、隠す",
            .@"app.update" => "最新のビルドに更新する（2回目で開き直す）",
            .@"app.init" => "初期設定をする（設定ファイル、辞書など）",
            .@"colors.choose" => "配色を選ぶ。端末に反映しながら試せる",
            .@"colors.choose_tab" => "このタブだけの配色を選ぶ",
            .@"glyph.choose" => "絵文字やアイコンを探して入れる",
            .@"glyph.four_corner" => "四角号碼で漢字を探して入れる",
            .@"palette.open" => "コマンドパレットを開く。開いていれば閉じる",
            .@"palette.up" => "上の操作へ",
            .@"palette.down" => "下の操作へ",
            .@"palette.assign_key" => "選んだ操作にキーを割り当てる",
            .@"palette.close" => "コマンドパレットを閉じる",
            .@"key_capture.cancel" => "割り当てをやめる",
            .@"key_capture.clear" => "操作のキーを外す",
            .@"settings.open" => "設定画面を開く。開いていれば閉じる",
            .@"settings.close" => "設定画面を閉じる",
            .@"settings.up" => "上の項目へ",
            .@"settings.down" => "下の項目へ",
            .@"settings.decrease" => "値を減らす、前の選択肢にする",
            .@"settings.increase" => "値を増やす、次の選択肢にする",
            .@"settings.edit" => "項目を変える。文字なら入力を始める",
            .@"settings.reset" => "既定に戻す。並びの中の1つなら消す",
            .@"confirm.yes" => "はい",
            .@"confirm.no" => "いいえ",
            .@"line_edit.accept" => "入力を決定",
            .@"line_edit.cancel" => "入力を取り消す",
            .@"line_edit.left" => "左へ",
            .@"line_edit.right" => "右へ",
            .@"line_edit.home" => "先頭へ",
            .@"line_edit.end" => "末尾へ",
            .@"line_edit.delete_left" => "カーソルの前の1字を消す",
            .@"line_edit.delete_right" => "カーソル位置の1字を消す",
            .@"line_edit.kill_to_start" => "先頭まで消す",
            .@"line_edit.kill_to_end" => "末尾まで消す",
            .@"skk.toggle" => "SKK 自体の入切",
            .@"skk.kakutei" => "確定。ascii と全角英数ではひらがなへ",
            .@"skk.enter" => "確定して Enter も送る",
            .@"skk.cancel" => "変換や入力を取り消す",
            .@"skk.backspace" => "1字消す",
            .@"skk.ascii_mode" => "ascii モードへ",
            .@"skk.zenkaku_mode" => "全角英数モードへ",
            .@"skk.abbrev_mode" => "abbrev を開始",
            .@"skk.toggle_kana" => "ひらがなとカタカナを切り替える",
            .@"skk.toggle_halfwidth_kana" => "半角カナに切り替える（jisx0201 が有効なとき）",
            .@"skk.toggle_zenkaku" => "全角英数モードで文字種を切り替える",
            .@"skk.kakutei_zenkaku" => "全角にして確定",
            .@"skk.set_henkan_point" => "▽を開始",
            .@"skk.start_henkan" => "変換を開始",
            .@"skk.affix" => "接頭辞または接尾辞として変換",
            .@"skk.complete" => "見出しを補完",
            .@"skk.complete_and_henkan" => "見出しを補完して変換",
            .@"skk.next_completion" => "次の補完",
            .@"skk.previous_completion" => "前の補完",
            .@"skk.next_candidate" => "次の候補",
            .@"skk.previous_candidate" => "前の候補",
            .@"skk.delete_candidate" => "候補を個人辞書から消す",
            .@"skk.next_page" => "候補一覧の次のページ",
            .@"skk.previous_page" => "候補一覧の前のページ",
            .@"skk.register_word" => "辞書登録",
            .@"skk.toggle_annotation" => "注釈の表示を切り替える",
            .@"skk.insert_date" => "今日の日付",
            .@"skk.input_by_code" => "文字コードで入力",
        };
    }

    /// コピーモードの外でも使え、入ってから行う
    pub fn entersCopyMode(self: Action) bool {
        return switch (self) {
            .@"copy_mode.search_backward", .@"copy_mode.previous_prompt", .@"copy_mode.select_output" => true,
            else => false,
        };
    }

    /// その文脈で意味を持つか。持たない割り当ては設定の誤りとして扱う。
    pub fn allowedIn(self: Action, context: Context) bool {
        if (self == .@"skk.toggle" or self == .@"settings.open" or self == .@"palette.open" or self == .@"copy_mode.open") return true;
        const name = @tagName(self);
        const context_name = @tagName(context);
        if (std.mem.startsWith(u8, name, "skk.")) return std.mem.startsWith(u8, context_name, "skk.");
        if (std.mem.startsWith(u8, name, "confirm.")) return context == .confirm;
        if (std.mem.startsWith(u8, name, "line_edit.")) return context == .line_edit;
        if (std.mem.startsWith(u8, name, "settings.")) return context == .settings;
        if (std.mem.startsWith(u8, name, "palette.")) return context == .palette;
        if (std.mem.startsWith(u8, name, "copy_mode.")) return context == .copy_mode or (context == .global and self.entersCopyMode());
        if (std.mem.startsWith(u8, name, "key_capture.")) return context == .key_capture;
        return true;
    }

    /// コマンドパレットに出すか。場面の限られる操作と、1行ずつの移動は出さない
    pub fn inPalette(self: Action) bool {
        return switch (self) {
            .send_text, .@"palette.open", .@"scroll.line_up", .@"scroll.line_down" => false,
            .@"settings.open" => true,
            .@"skk.toggle" => false,
            else => self.allowedIn(.global),
        };
    }
};

test "全 Action がどこかの文脈で割り当て可能" {
    for (std.enums.values(Action)) |action| {
        for (std.enums.values(Context)) |context| {
            if (action.allowedIn(context)) break;
        } else return error.TestUnexpectedResult;
        try std.testing.expect(action.description().len > 0);
    }
}
