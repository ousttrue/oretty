//! SKK の状態機械。キー入力を受け取り、シェルへ送る文字列と画面に出す内容を返す。
//!
//! OS、ウィンドウ、時刻、ファイルに依存しない。基準は DDSKK の既定の動作（CLAUDE.md 7章）。
//! 辞書登録の入力は受けず、始めてほしいと頼むだけ。登録する語は `finishRegistration` で受け取る。
//! 補完、接頭辞・接尾辞、`@`、`\` は P4 で作る。それまでの扱いは `unsupported` を参照。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("../app/action.zig").Action;
const Context = @import("../app/action.zig").Context;
const dict = @import("dict.zig");
const kana = @import("kana.zig");
const romaji = @import("romaji.zig");

pub const Mode = enum { ascii, hiragana, katakana, zenkaku };

pub const Options = struct {
    egg_like_newline: bool = false,
    delete_implies_kakutei: bool = true,
    auto_start_henkan: bool = true,
    show_candidates_nth: u32 = 5,
    /// 小文字で書いても大文字で書いても、両方のキーに反応する
    candidate_keys: []const u8 = "asdfjkl",
    /// A から Z だけを含む
    henkan_point_keys: []const u8 = "ABCDEFGHIJKMNOPRSTUVWYZ",
};

/// 個人辞書とシステム辞書をまとめたもの。渡す文字列は呼び出しの間だけ有効。
pub const Dictionary = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        search: *const fn (*anyopaque, dict.Query, *dict.Candidates) Allocator.Error!void,
        /// 確定した候補を個人辞書の先頭に置く
        learn: *const fn (*anyopaque, dict.Query, dict.Candidate) Allocator.Error!void,
        /// 候補を個人辞書から消す
        purge: *const fn (*anyopaque, dict.Query, dict.Candidate) Allocator.Error!void,
    };
};

/// すべてのペインで共有するもの。設定を読み直したら、中身を入れ替える。
pub const Env = struct {
    table: romaji.Table,
    options: Options,
    dictionary: Dictionary,
};

/// 1回のキー入力。`Engine.context()` の文脈で keymap を引いた結果を入れる。
pub const Input = struct {
    /// 割り当てがなければ null
    action: ?Action = null,
    /// 文字を打つキーでなければ null。空白も文字に含む
    char: ?u21 = null,
};

pub const Result = struct {
    /// false なら、`commit` を送った後でこのキーを次の文脈へ回す
    consumed: bool,
    /// シェルへ送る UTF-8。次の `feed` まで有効
    commit: []const u8,
    request: Request = .none,

    pub const Request = enum {
        none,
        /// 候補を消してよいか利用者に確かめ、よければ `deleteCandidate` を呼ぶ
        confirm_delete,
        /// 辞書に登録する語を尋ね、`finishRegistration` か `cancelRegistration` を呼ぶ。
        /// それまで `feed` は呼ばない。見出しは `registration`
        register,
    };
};

/// 画面に短く出す知らせ
pub const Notice = enum {
    none,
    /// 辞書登録を重ねすぎた
    too_deep,
    /// すでに▽にいる
    already_preedit,
    /// 一覧にないキー
    invalid_key,
    /// まだ作っていない機能
    unsupported,
};

/// 画面に出す内容。文字列は次の `feed` まで有効。
pub const View = struct {
    mode: Mode,
    state: State,
    abbrev: bool,
    notice: Notice,
    /// まだかなになっていないローマ字
    pending: []const u8,
    /// ▽と `list` の見出し。▼では使わない
    midashi: []const u8 = "",
    /// 送り仮名の入力に入ったか（`▽か*k` の `*` を出すか）
    okuri_started: bool = false,
    okuri: []const u8 = "",
    /// ▼で、送り仮名の後に続く句読点など
    suffix: []const u8 = "",
    /// ▼の候補。`list` では null
    candidate: ?dict.Candidate = null,
    /// `list` で今のページに出す候補。選択キーは `Options.candidate_keys` の同じ番目
    page: []const dict.Candidate = &.{},
    /// `list` で、今のページより後にある候補の数
    remaining: usize = 0,
    show_annotation: bool = false,
};

pub const State = enum {
    /// ■
    direct,
    /// ▽
    preedit,
    /// ▼
    select,
    /// 候補一覧
    list,
};

pub const Engine = struct {
    gpa: Allocator,
    env: *const Env,
    enabled: bool = true,
    mode: Mode = .ascii,
    /// `preedit` 以降で、英字の見出しを打っているか
    abbrev: bool = false,
    state: State = .direct,
    notice: Notice = .none,
    show_annotation: bool = false,
    converter: romaji.Converter,

    /// 打ったままの見出し。カタカナモードならカタカナ
    midashi: std.ArrayList(u8) = .empty,
    okuri_started: bool = false,
    /// 送り仮名を始めたときに打った字
    okuri_key: u8 = 0,
    okuri: std.ArrayList(u8) = .empty,
    suffix: std.ArrayList(u8) = .empty,

    /// 検索に使った見出し。ひらがなで、送りありなら子音を付ける
    query_midashi: std.ArrayList(u8) = .empty,
    query_okuri: std.ArrayList(u8) = .empty,
    candidates: dict.Candidates,
    /// 今の候補。`list` ではページの先頭
    index: usize = 0,
    /// 辞書登録の答えを待っている
    registering: bool = false,

    out: std.ArrayList(u8) = .empty,
    /// ローマ字変換の出力を一時的に受ける
    scratch: std.ArrayList(u8) = .empty,

    const Outcome = enum {
        consumed,
        pass,
        /// 操作として扱えないので、打った文字として処理する
        as_char,
    };

    /// `env` は Engine より長く、同じ場所に置いておくこと。
    pub fn init(gpa: Allocator, env: *const Env) Engine {
        return .{
            .gpa = gpa,
            .env = env,
            .converter = .{ .table = &env.table },
            .candidates = .init(gpa),
        };
    }

    pub fn deinit(self: *Engine) void {
        self.candidates.deinit();
        inline for (.{ "midashi", "okuri", "suffix", "query_midashi", "query_okuri", "out", "scratch" }) |name| {
            @field(self, name).deinit(self.gpa);
        }
        self.* = undefined;
    }

    /// 次のキーを引く文脈。null なら SKK は切られている。
    pub fn context(self: *const Engine) ?Context {
        if (!self.enabled) return null;
        return switch (self.state) {
            .select => .@"skk.henkan",
            .list => .@"skk.list",
            .preedit => if (self.abbrev) .@"skk.abbrev" else .@"skk.midashi",
            .direct => switch (self.mode) {
                .ascii => .@"skk.ascii",
                .zenkaku => .@"skk.zenkaku",
                .hiragana, .katakana => .@"skk.kana",
            },
        };
    }

    /// 未確定のものがあるか
    pub fn composing(self: *const Engine) bool {
        return self.enabled and (self.state != .direct or self.converter.len > 0);
    }

    pub fn view(self: *const Engine) View {
        var v: View = .{
            .mode = self.mode,
            .state = self.state,
            .abbrev = self.abbrev,
            .notice = self.notice,
            .pending = self.converter.pending(),
            .show_annotation = self.show_annotation,
        };
        if (self.state == .direct) return v;
        v.okuri = self.okuri.items;
        v.suffix = self.suffix.items;
        switch (self.state) {
            .direct => unreachable,
            .preedit => {
                v.midashi = self.midashi.items;
                v.okuri_started = self.okuri_started;
            },
            .select => v.candidate = self.candidates.items()[self.index],
            .list => {
                const rest = self.candidates.items()[self.index..];
                v.page = rest[0..@min(rest.len, self.pageSize())];
                v.remaining = rest.len - v.page.len;
                v.midashi = self.midashi.items;
            },
        }
        return v;
    }

    /// 割り当てのないキーも渡すこと。矢印キーなどを打つと、■で溜まっている `n` を `ん` にする。
    pub fn feed(self: *Engine, input: Input) Allocator.Error!Result {
        std.debug.assert(!self.registering);
        self.out.clearRetainingCapacity();
        self.notice = .none;
        if (!self.enabled) {
            if (input.action != .@"skk.toggle") return self.result(.pass);
            self.enabled = true;
            return self.result(.consumed);
        }

        // `zl` のように、続ければローマ字になるキーは操作にしない
        const continues = if (input.char) |c| self.converter.continues(c) else false;
        if (input.action) |action| if (!continues) {
            if (action == .@"skk.delete_candidate" and self.state == .select) {
                return .{ .consumed = true, .commit = "", .request = .confirm_delete };
            }
            const outcome = try self.perform(action, input.char != null);
            if (outcome != .as_char) return self.result(outcome);
        };
        if (input.char) |c| return self.result(try self.typeChar(c));

        // SKK が知らないキー。未確定の文字列は残したまま、キーだけを次へ回す
        if (self.state == .direct) try self.converter.flush(self.gpa, self.kanaMode(), &self.out);
        return self.result(.pass);
    }

    /// `Request.confirm_delete` に「はい」と答えたときに呼ぶ。
    pub fn deleteCandidate(self: *Engine) Allocator.Error!void {
        if (self.state != .select) return;
        try self.dictionary().vtable.purge(self.dictionary().ptr, self.query(), self.candidates.items()[self.index]);
        self.reset();
    }

    /// 登録する語の見出し。次の `feed` まで有効。
    pub fn registration(self: *const Engine) dict.Query {
        std.debug.assert(self.registering);
        return self.query();
    }

    /// 語を登録して確定する。シェルへ送る文字列を返す。
    pub fn finishRegistration(self: *Engine, word: []const u8) Allocator.Error![]const u8 {
        std.debug.assert(self.registering and word.len > 0);
        self.out.clearRetainingCapacity();
        // 失敗しても、登録の前に戻って続けられるようにする
        errdefer self.cancelRegistration();
        try self.dictionary().vtable.learn(self.dictionary().ptr, self.query(), .{ .word = word, .annotation = "" });
        for ([_][]const u8{ word, self.okuri.items, self.suffix.items }) |text| try self.out.appendSlice(self.gpa, text);
        self.registering = false;
        self.reset();
        return self.out.items;
    }

    /// 登録をやめる。候補があれば最後に見せていたものへ、なければ▽へ戻る。
    pub fn cancelRegistration(self: *Engine) void {
        self.registering = false;
        self.notice = .none;
        if (self.state == .preedit) self.backToPreedit() catch self.reset();
    }

    fn result(self: *const Engine, outcome: Outcome) Result {
        return .{
            .consumed = outcome != .pass,
            .commit = self.out.items,
            .request = if (self.registering) .register else .none,
        };
    }

    // ---- 操作 ----

    fn perform(self: *Engine, action: Action, has_char: bool) Allocator.Error!Outcome {
        switch (action) {
            .@"skk.toggle" => {
                try self.commit();
                self.enabled = false;
            },
            .@"skk.kakutei" => switch (self.mode) {
                .ascii, .zenkaku => self.mode = .hiragana,
                .hiragana, .katakana => try self.commit(),
            },
            .@"skk.enter" => {
                const was_direct = self.state == .direct;
                try self.commit();
                if (was_direct or !self.env.options.egg_like_newline) return .pass;
            },
            .@"skk.cancel" => switch (self.state) {
                .direct => if (!self.converter.clear()) return .pass,
                .preedit => self.reset(),
                .select, .list => try self.backToPreedit(),
            },
            .@"skk.backspace" => return self.backspace(),
            .@"skk.ascii_mode" => {
                try self.commit();
                self.mode = .ascii;
            },
            .@"skk.zenkaku_mode" => {
                try self.commit();
                self.mode = .zenkaku;
            },
            .@"skk.abbrev_mode" => {
                if (self.state == .preedit) {
                    self.notice = .already_preedit;
                    return .consumed;
                }
                try self.commit();
                self.mode = self.kanaModeAsMode();
                self.state = .preedit;
                self.abbrev = true;
            },
            .@"skk.toggle_kana" => {
                if (self.state == .preedit) {
                    try self.commitSwapped();
                } else {
                    try self.commit();
                    self.mode = if (self.mode == .katakana) .hiragana else .katakana;
                }
            },
            .@"skk.toggle_zenkaku" => {
                // 全角英数に入る前のかなは覚えていないので、ひらがなの反対にする
                if (self.mode != .zenkaku) return .as_char;
                self.mode = .katakana;
            },
            .@"skk.kakutei_zenkaku" => {
                if (self.state != .preedit) return .pass;
                try self.flushToPreedit();
                try appendZenkaku(self.gpa, &self.out, self.midashi.items);
                try appendZenkaku(self.gpa, &self.out, self.okuri.items);
                self.reset();
            },
            .@"skk.set_henkan_point" => try self.beginPreedit(),
            .@"skk.start_henkan" => switch (self.state) {
                .direct => return .as_char,
                .preedit => try self.startHenkan(),
                .select, .list => try self.next(),
            },
            .@"skk.next_candidate", .@"skk.next_page" => switch (self.state) {
                .direct, .preedit => return .as_char,
                .select, .list => try self.next(),
            },
            .@"skk.previous_candidate", .@"skk.previous_page" => switch (self.state) {
                .direct, .preedit => return .as_char,
                .select, .list => try self.previous(),
            },
            .@"skk.register_word" => switch (self.state) {
                .direct, .preedit => return .as_char,
                .select, .list => self.registering = true,
            },
            .@"skk.toggle_annotation" => self.show_annotation = !self.show_annotation,
            // jisx0201 はまだ作っていない。無効なときと同じく、シェルへ回す
            .@"skk.toggle_halfwidth_kana" => return .pass,
            .@"skk.delete_candidate" => return .as_char, // ▼では `feed` が処理した
            .@"skk.affix",
            .@"skk.complete",
            .@"skk.complete_and_henkan",
            .@"skk.next_completion",
            .@"skk.previous_completion",
            .@"skk.insert_date",
            .@"skk.input_by_code",
            => return self.unsupported(has_char),
            else => return .as_char, // SKK の操作ではない。router が処理するはず
        }
        return .consumed;
    }

    /// P4 で作る操作。`@` や `>` のように文字を打つキーなら、その文字を入れる。
    /// `Tab` のようなキーは、変換中にシェルへ漏れないように何もしない。
    fn unsupported(self: *Engine, has_char: bool) Outcome {
        if (has_char and self.state != .list) return .as_char;
        self.notice = .unsupported;
        return .consumed;
    }

    fn backspace(self: *Engine) Allocator.Error!Outcome {
        switch (self.state) {
            .direct => return if (self.converter.backspace()) .consumed else .pass,
            .preedit => {
                if (self.converter.backspace() or popCodepoint(&self.okuri)) {
                    if (self.converter.len == 0 and self.okuri.items.len == 0) self.okuri_started = false;
                } else if (!popCodepoint(&self.midashi)) self.reset();
            },
            .select, .list => {
                if (!self.env.options.delete_implies_kakutei) {
                    try self.previous();
                    return .consumed;
                }
                try self.commit();
                _ = popCodepoint(&self.out);
            },
        }
        return .consumed;
    }

    // ---- 文字 ----

    fn typeChar(self: *Engine, c: u21) Allocator.Error!Outcome {
        if (self.state == .list) {
            if (self.candidateForKey(c)) |i| {
                self.index = i;
                try self.commit();
            } else self.notice = .invalid_key;
            return .consumed;
        }
        if (self.state == .select) try self.commit();

        if (self.state == .preedit and self.abbrev) {
            try kana.appendCodepoint(self.gpa, &self.midashi, c);
            return .consumed;
        }
        switch (self.mode) {
            .ascii => return .pass,
            .zenkaku => try kana.appendCodepoint(self.gpa, &self.out, toZenkaku(c)),
            .hiragana, .katakana => {
                const is_point = self.isHenkanPoint(c);
                const lower: u21 = if (is_point) c + ('a' - 'A') else c;
                if (self.state == .preedit) {
                    if (is_point) try self.beginOkuri(@intCast(lower));
                    try self.typePreedit(lower);
                } else if (is_point) {
                    try self.beginPreedit();
                    try self.typePreedit(lower);
                } else try self.converter.feed(self.gpa, c, self.kanaMode(), &self.out);
            },
        }
        return .consumed;
    }

    fn typePreedit(self: *Engine, c: u21) Allocator.Error!void {
        self.scratch.clearRetainingCapacity();
        try self.converter.feed(self.gpa, c, self.kanaMode(), &self.scratch);
        const text = self.scratch.items;

        if (self.okuri_started) {
            try self.okuri.appendSlice(self.gpa, text);
            // `っ` の後に子音が残っていれば、続きを待つ
            if (self.okuri.items.len > 0 and self.converter.len == 0) try self.startHenkan();
            return;
        }
        if (self.env.options.auto_start_henkan) {
            const last_start = lastCodepointStart(text);
            if (startsHenkan(text[last_start..]) and self.midashi.items.len + last_start > 0) {
                try self.midashi.appendSlice(self.gpa, text[0..last_start]);
                try self.suffix.appendSlice(self.gpa, text[last_start..]);
                return self.startHenkan();
            }
        }
        try self.midashi.appendSlice(self.gpa, text);
    }

    /// ▽で変換位置のキーが打たれた。`c` は小文字にしたもの。
    /// 送り仮名を始められないときは何もしない（ただの小文字として扱われる）。
    fn beginOkuri(self: *Engine, c: u8) Allocator.Error!void {
        if (self.okuri_started or self.midashi.items.len == 0) return;
        // 数値と接頭辞の直後は、送り仮名にしない
        const last = self.midashi.items[lastCodepointStart(self.midashi.items)..];
        switch (std.unicode.utf8Decode(last) catch unreachable) {
            '0'...'9', '０'...'９', '>', '<', '?' => return,
            else => {},
        }

        const pending = self.converter.pending();
        const table = &self.env.table;
        if (pending.len == 1 and pending[0] == c and isSokuon(table, c)) {
            // TasSi は TaSSi と同じ
            _ = self.converter.clear();
            try self.appendKana(&self.okuri, "っ");
        } else if (pending.len > 0 and !table.rules.contains(pending) and self.converter.continues(c)) {
            // ArukU は AruKu と同じ。打ちかけの子音ごと送り仮名にする
        } else {
            try self.converter.flush(self.gpa, self.kanaMode(), &self.midashi);
        }
        self.okuri_started = true;
        self.okuri_key = c;
    }

    /// ▽に入る。打ちかけの子音は▽の中へ持ち込む（`kAnji` は `Kanji` と同じ）。
    fn beginPreedit(self: *Engine) Allocator.Error!void {
        const keep_pending = self.state == .direct and !self.env.table.rules.contains(self.converter.pending());
        if (!keep_pending) try self.commit();
        self.state = .preedit;
    }

    // ---- 変換 ----

    fn startHenkan(self: *Engine) Allocator.Error!void {
        try self.flushToPreedit();
        if (self.midashi.items.len == 0) return self.reset();

        self.query_midashi.clearRetainingCapacity();
        self.query_okuri.clearRetainingCapacity();
        const end = std.mem.indexOfScalar(u8, self.midashi.items, ' ') orelse self.midashi.items.len;
        try self.appendSearchForm(&self.query_midashi, self.midashi.items[0..end]);
        if (self.okuri.items.len > 0) {
            try self.appendSearchForm(&self.query_okuri, self.okuri.items);
            try self.query_midashi.append(self.gpa, okuriConsonant(self.query_okuri.items) orelse self.okuri_key);
        }

        self.candidates.deinit();
        self.candidates = .init(self.gpa);
        try self.dictionary().vtable.search(self.dictionary().ptr, self.query(), &self.candidates);
        if (self.candidates.items().len == 0) {
            self.registering = true;
            return;
        }
        self.index = 0;
        self.state = if (self.listStart() == 0) .list else .select;
    }

    fn next(self: *Engine) Allocator.Error!void {
        const step = if (self.state == .list) self.pageSize() else 1;
        if (self.index + step >= self.candidates.items().len) {
            self.registering = true;
            return;
        }
        self.index += step;
        if (self.index >= self.listStart()) self.state = .list;
    }

    fn previous(self: *Engine) Allocator.Error!void {
        const first = self.listStart();
        if (self.state == .list and self.index >= first + self.pageSize()) {
            self.index -= self.pageSize();
            return;
        }
        // 一覧の最初のページからは、1つずつ出していた最後の候補へ戻る
        if (self.state == .list) self.index = @min(self.index, first);
        if (self.index == 0) return self.backToPreedit();
        self.index -= 1;
        self.state = .select;
    }

    /// 見出しを残して▽へ戻る。送り仮名や句読点は見出しにつなげる。
    fn backToPreedit(self: *Engine) Allocator.Error!void {
        try self.midashi.appendSlice(self.gpa, self.okuri.items);
        try self.midashi.appendSlice(self.gpa, self.suffix.items);
        self.okuri.clearRetainingCapacity();
        self.suffix.clearRetainingCapacity();
        self.okuri_started = false;
        self.state = .preedit;
    }

    /// 今の内容を `out` に出して■へ戻る。▼なら学習する。
    fn commit(self: *Engine) Allocator.Error!void {
        switch (self.state) {
            .direct => return self.converter.flush(self.gpa, self.kanaMode(), &self.out),
            .preedit => {
                try self.flushToPreedit();
                try self.out.appendSlice(self.gpa, self.midashi.items);
            },
            .select, .list => {
                const candidate = self.candidates.items()[self.index];
                try self.dictionary().vtable.learn(self.dictionary().ptr, self.query(), candidate);
                try self.out.appendSlice(self.gpa, candidate.word);
            },
        }
        try self.out.appendSlice(self.gpa, self.okuri.items);
        try self.out.appendSlice(self.gpa, self.suffix.items);
        self.reset();
    }

    /// ▽のかなを入れ替えて確定する。最初のかながひらがなならカタカナへ、カタカナなら逆にする。
    fn commitSwapped(self: *Engine) Allocator.Error!void {
        try self.flushToPreedit();
        try self.midashi.appendSlice(self.gpa, self.okuri.items);
        var it = std.unicode.Utf8View.initUnchecked(self.midashi.items).iterator();
        const from: kana.Kana = while (it.nextCodepoint()) |c| switch (c) {
            'ぁ'...'ゖ' => break .hiragana,
            'ァ'...'ヶ' => break .katakana,
            else => {},
        } else .hiragana;
        switch (from) {
            .hiragana => try kana.appendKatakana(self.gpa, &self.out, self.midashi.items),
            .katakana => try kana.appendHiragana(self.gpa, &self.out, self.midashi.items),
        }
        self.reset();
    }

    fn reset(self: *Engine) void {
        _ = self.converter.clear();
        self.midashi.clearRetainingCapacity();
        self.okuri.clearRetainingCapacity();
        self.suffix.clearRetainingCapacity();
        self.okuri_started = false;
        self.abbrev = false;
        self.state = .direct;
    }

    // ---- 補助 ----

    fn dictionary(self: *const Engine) Dictionary {
        return self.env.dictionary;
    }

    fn query(self: *const Engine) dict.Query {
        const okuri = self.query_okuri.items;
        return .{
            .section = if (okuri.len > 0) .okuri_ari else .okuri_nasi,
            .midashi = self.query_midashi.items,
            .okuri = if (okuri.len > 0) okuri else null,
        };
    }

    fn kanaMode(self: *const Engine) kana.Kana {
        return if (self.mode == .katakana) .katakana else .hiragana;
    }

    fn kanaModeAsMode(self: *const Engine) Mode {
        return if (self.mode == .katakana) .katakana else .hiragana;
    }

    fn pageSize(self: *const Engine) usize {
        return self.env.options.candidate_keys.len;
    }

    /// 一覧の最初に出す候補の番号
    fn listStart(self: *const Engine) usize {
        return self.env.options.show_candidates_nth - 1;
    }

    fn candidateForKey(self: *const Engine, c: u21) ?usize {
        if (c >= 0x80) return null;
        for (self.env.options.candidate_keys, self.index..) |key, i| {
            if (i >= self.candidates.items().len) return null;
            if (std.ascii.toLower(key) == std.ascii.toLower(@intCast(c))) return i;
        }
        return null;
    }

    fn isHenkanPoint(self: *const Engine, c: u21) bool {
        if (c < 'A' or c > 'Z') return false;
        return std.mem.indexOfScalar(u8, self.env.options.henkan_point_keys, @intCast(c)) != null;
    }

    /// 打ちかけのローマ字を、送り仮名か見出しに入れる。
    fn flushToPreedit(self: *Engine) Allocator.Error!void {
        const target = if (self.okuri_started) &self.okuri else &self.midashi;
        try self.converter.flush(self.gpa, self.kanaMode(), target);
    }

    fn appendKana(self: *Engine, out: *std.ArrayList(u8), hiragana: []const u8) Allocator.Error!void {
        switch (self.kanaMode()) {
            .hiragana => try out.appendSlice(self.gpa, hiragana),
            .katakana => try kana.appendKatakana(self.gpa, out, hiragana),
        }
    }

    /// 辞書の見出しはひらがななので、カタカナモードでは直してから探す。
    fn appendSearchForm(self: *Engine, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
        if (self.mode == .katakana and !self.abbrev) {
            try kana.appendHiragana(self.gpa, out, text);
        } else try out.appendSlice(self.gpa, text);
    }
};

/// `cc` が `っ` になるか。`nn` や `mm` は `ん` なので違う。
fn isSokuon(table: *const romaji.Table, c: u8) bool {
    const rule = table.rules.get(&.{ c, c }) orelse return false;
    return std.mem.eql(u8, rule.hiragana, "っ");
}

/// 送りありの見出しに付ける子音。かなでなければ null。
fn okuriConsonant(okuri: []const u8) ?u8 {
    var it = std.unicode.Utf8View.initUnchecked(okuri).iterator();
    var c = it.nextCodepoint() orelse return null;
    if (c == 'っ') c = it.nextCodepoint() orelse 'っ';
    return switch (c) {
        'あ' => 'a',
        'い' => 'i',
        'う' => 'u',
        'え' => 'e',
        'お' => 'o',
        'か', 'き', 'く', 'け', 'こ' => 'k',
        'が', 'ぎ', 'ぐ', 'げ', 'ご' => 'g',
        'さ', 'し', 'す', 'せ', 'そ' => 's',
        'じ' => 'j',
        'ざ', 'ず', 'ぜ', 'ぞ' => 'z',
        'た', 'ち', 'つ', 'て', 'と', 'っ' => 't',
        'だ', 'ぢ', 'づ', 'で', 'ど' => 'd',
        'な', 'に', 'ぬ', 'ね', 'の', 'ん' => 'n',
        'は', 'ひ', 'ふ', 'へ', 'ほ' => 'h',
        'ば', 'び', 'ぶ', 'べ', 'ぼ' => 'b',
        'ぱ', 'ぴ', 'ぷ', 'ぺ', 'ぽ' => 'p',
        'ま', 'み', 'む', 'め', 'も' => 'm',
        'や', 'ゆ', 'よ' => 'y',
        'ら', 'り', 'る', 'れ', 'ろ' => 'r',
        'わ', 'を' => 'w',
        'ぁ', 'ぃ', 'ぅ', 'ぇ', 'ぉ', 'ゃ', 'ゅ', 'ょ', 'ゎ', 'ゐ', 'ゑ' => 'x',
        else => null,
    };
}

/// ▽で打つと自動で変換を始める文字か。
fn startsHenkan(text: []const u8) bool {
    if (text.len == 0) return false;
    return switch (std.unicode.utf8Decode(text) catch return false) {
        'を', '、', '。', '．', '，', '？', '！', '；', '：' => true,
        '」', '』', '】', '）', '》', '〉', '｝', '］', '〕', '”' => true,
        '.', ',', '?', '!', ';', ':', ')', '}', ']' => true,
        else => false,
    };
}

fn toZenkaku(c: u21) u21 {
    return switch (c) {
        ' ' => 0x3000,
        '!'...'~' => c + 0xFEE0,
        else => c,
    };
}

fn appendZenkaku(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| try kana.appendCodepoint(gpa, out, toZenkaku(c));
}

/// 最後の1文字の始まり。空なら 0。
fn lastCodepointStart(text: []const u8) usize {
    var i = text.len;
    while (i > 0) {
        i -= 1;
        if (text[i] & 0xC0 != 0x80) return i;
    }
    return 0;
}

fn popCodepoint(list: *std.ArrayList(u8)) bool {
    if (list.items.len == 0) return false;
    list.shrinkRetainingCapacity(lastCodepointStart(list.items));
    return true;
}

test {
    _ = @import("engine_test.zig");
}
