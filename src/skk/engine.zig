//! SKK の状態機械。キー入力を受け取り、シェルへ送る文字列と画面に出す内容を返す。
//!
//! OS、ウィンドウ、時刻、ファイルに依存しない。基準は DDSKK の既定の動作（CLAUDE.md 7章）。
//! 辞書登録と文字コードの入力は受けず、尋ねてほしいと頼むだけ。答えは `answer` で受け取る。

const std = @import("std");
const Allocator = std.mem.Allocator;
const Action = @import("../app/action.zig").Action;
const Context = @import("../app/action.zig").Context;
const dict = @import("dict.zig");
const char_code = @import("char_code.zig");
const date = @import("date.zig");
const kana = @import("kana.zig");
const number = @import("number.zig");
const romaji = @import("romaji.zig");

/// `halfwidth` は半角カナ
pub const Mode = enum { ascii, hiragana, katakana, halfwidth, zenkaku };

pub const Options = struct {
    egg_like_newline: bool = false,
    delete_implies_kakutei: bool = true,
    auto_start_henkan: bool = true,
    show_candidates_nth: u32 = 5,
    /// 小文字で書いても大文字で書いても、両方のキーに反応する
    candidate_keys: []const u8 = "asdfjkl",
    /// A から Z だけを含む
    henkan_point_keys: []const u8 = "ABCDEFGHIJKMNOPRSTUVWYZ",
    /// 半角カナを使うか
    jisx0201: bool = false,
};

/// 個人辞書の候補を、すべて先に出す
pub const Tier = enum { user, system };

/// 個人辞書とシステム辞書をまとめたもの。渡す文字列は呼び出しの間だけ有効。
pub const Dictionary = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        search: *const fn (*anyopaque, Tier, dict.Query, *dict.Candidates) Allocator.Error!void,
        /// 使ったことのある見出しのうち、続きがあるものを新しい順に足す。文字列は arena に置く
        complete: *const fn (*anyopaque, arena: Allocator, prefix: []const u8, *std.ArrayList([]const u8)) Allocator.Error!void,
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
    today: *const fn () ?date.Date = unknownDate,

    fn unknownDate() ?date.Date {
        return null;
    }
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
        /// `question` の答えを利用者に尋ね、`answer` か `cancelQuestion` を呼ぶ。
        /// それまで `feed` は呼ばない
        ask,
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
    /// 補完できる見出しがない
    no_completion,
    /// 文字コードとして読めない
    invalid_code,
    /// 数値の候補の書き方（`#1` など）
    number_kinds,
};

/// 利用者に尋ねること。文字列は次の `feed` まで有効。
pub const Question = union(enum) {
    /// 辞書に登録する語
    word: struct { query: dict.Query, numeric: bool },
    char_code,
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

    /// 打ったままの見出し。カタカナモードならカタカナ、半角カナモードなら半角カナ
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
    /// `candidates` と同じ番目に、その候補の出どころを置く。中身は `candidates` の arena にある
    origins: std.ArrayList(Origin) = .empty,
    /// 見出しに数字があるときの、`#` に置き換えたもの。置き場所は同じ arena
    numeric: ?number.Key = null,
    asking: ?std.meta.Tag(Question) = null,

    /// 直前の操作が補完か
    completing: bool = false,
    completions: std.heap.ArenaAllocator,
    completion_list: []const []const u8 = &.{},
    completion_index: usize = 0,

    out: std.ArrayList(u8) = .empty,
    /// ローマ字変換の出力を一時的に受ける
    scratch: std.ArrayList(u8) = .empty,

    const Origin = struct {
        /// 辞書に書かれたままの候補
        raw: dict.Candidate,
        kind: enum {
            plain,
            /// `#` を使った見出しにあったもの
            numeric,
            /// 日付。辞書には残さない
            generated,
        } = .plain,
    };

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
            .completions = .init(gpa),
        };
    }

    pub fn deinit(self: *Engine) void {
        self.candidates.deinit();
        self.completions.deinit();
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
                .hiragana, .katakana, .halfwidth => .@"skk.kana",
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
        std.debug.assert(self.asking == null);
        self.out.clearRetainingCapacity();
        self.notice = .none;
        const completing = self.completing;
        self.completing = false;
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
            const outcome = try self.perform(action, input.char != null, completing);
            if (outcome != .as_char) return self.result(outcome);
        };
        if (input.char) |c| return self.result(try self.typeChar(c));

        // SKK が知らないキー。未確定の文字列は残したまま、キーだけを次へ回す
        if (self.state == .direct) try self.flushKana(&self.out);
        return self.result(.pass);
    }

    /// `Request.confirm_delete` に「はい」と答えたときに呼ぶ。
    pub fn deleteCandidate(self: *Engine) Allocator.Error!void {
        if (self.state != .select) return;
        const origin = self.origins.items[self.index];
        try self.dictionary().vtable.purge(self.dictionary().ptr, self.query(origin.kind == .numeric), origin.raw);
        self.reset();
    }

    pub fn question(self: *const Engine) Question {
        return switch (self.asking.?) {
            .word => .{ .word = .{ .query = self.query(self.numeric != null), .numeric = self.numeric != null } },
            .char_code => .char_code,
        };
    }

    /// 答えを受け取り、シェルへ送る文字列を返す。空の答えは `cancelQuestion` と同じ。
    pub fn answer(self: *Engine, text: []const u8) Allocator.Error![]const u8 {
        self.out.clearRetainingCapacity();
        const trimmed = trimSpaces(text);
        const asked = self.asking.?;
        // 失敗しても、尋ねる前に戻って続けられるようにする
        errdefer if (self.asking != null) self.cancelQuestion();
        if (trimmed.len == 0) {
            self.cancelQuestion();
            return "";
        }
        switch (asked) {
            .word => try self.registerWord(trimmed),
            .char_code => {
                self.cancelQuestion();
                const c = char_code.parse(trimmed) orelse {
                    self.notice = .invalid_code;
                    return "";
                };
                try kana.appendCodepoint(self.gpa, if (self.state == .preedit) &self.midashi else &self.out, c);
            },
        }
        return self.out.items;
    }

    fn registerWord(self: *Engine, word: []const u8) Allocator.Error!void {
        const d = self.dictionary();
        try d.vtable.learn(d.ptr, self.query(self.numeric != null), .{ .word = word, .annotation = "" });
        var shown = word;
        if (self.numeric) |key| {
            // `#4` で複数の結果があれば、最初のものにする
            const results = try number.expand(self.candidates.arena.allocator(), word, key.numbers, self.lookup());
            if (results.len > 0) shown = results[0];
        }
        for ([_][]const u8{ shown, self.okuri.items, self.suffix.items }) |part| try self.out.appendSlice(self.gpa, part);
        self.asking = null;
        self.reset();
    }

    /// 尋ねるのをやめる。登録なら、候補があれば最後に見せていたものへ、なければ▽へ戻る。
    pub fn cancelQuestion(self: *Engine) void {
        const asked = self.asking orelse return;
        self.asking = null;
        self.notice = .none;
        if (asked == .word and self.state == .preedit) self.backToPreedit() catch self.reset();
    }

    fn result(self: *const Engine, outcome: Outcome) Result {
        return .{
            .consumed = outcome != .pass,
            .commit = self.out.items,
            .request = if (self.asking != null) .ask else .none,
        };
    }

    // ---- 操作 ----

    fn perform(self: *Engine, action: Action, has_char: bool, completing: bool) Allocator.Error!Outcome {
        switch (action) {
            .@"skk.toggle" => {
                try self.commit();
                self.enabled = false;
            },
            .@"skk.kakutei" => switch (self.mode) {
                .ascii, .zenkaku => self.mode = .hiragana,
                .hiragana, .katakana, .halfwidth => try self.commit(),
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
                // 半角カナでは `q` も、ひらがなへ戻る
                if (self.mode == .halfwidth) {
                    try self.toggleHalfwidth();
                } else if (self.state == .preedit) {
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
                .select, .list => self.asking = .word,
            },
            .@"skk.toggle_annotation" => self.show_annotation = !self.show_annotation,
            .@"skk.toggle_halfwidth_kana" => {
                if (!self.env.options.jisx0201) return .pass;
                try self.toggleHalfwidth();
            },
            .@"skk.delete_candidate" => return .as_char, // ▼では `feed` が処理した
            .@"skk.affix" => switch (self.state) {
                .direct => return .as_char,
                .preedit => {
                    try self.flushToPreedit();
                    if (self.okuri_started) try self.backToPreedit();
                    const first = self.midashi.items.len == 0;
                    // 辞書では、接頭辞も接尾辞も `>` で書く
                    try self.midashi.append(self.gpa, '>');
                    if (!first) try self.startHenkan();
                },
                .select, .list => {
                    try self.commit();
                    self.state = .preedit;
                    try self.midashi.append(self.gpa, '>');
                },
            },
            .@"skk.complete" => {
                if (self.state != .preedit) return .as_char;
                try self.complete(if (completing) .next else .first);
            },
            .@"skk.next_completion", .@"skk.previous_completion" => {
                if (self.state != .preedit or (!completing and has_char)) return .as_char;
                if (!completing) {
                    self.notice = .no_completion;
                } else try self.complete(if (action == .@"skk.next_completion") .next else .previous);
            },
            .@"skk.complete_and_henkan" => {
                if (self.state != .preedit) return .as_char;
                try self.complete(if (completing) .next else .first);
                self.completing = false;
                self.notice = .none;
                try self.startHenkan();
            },
            .@"skk.insert_date" => {
                if (self.state == .preedit and (self.midashi.items.len > 0 or self.converter.len > 0)) return .as_char;
                const today = self.env.today() orelse return .as_char;
                try self.commit();
                try self.startDate(today);
            },
            .@"skk.input_by_code" => {
                if (self.okuri_started and self.state == .preedit) return .as_char;
                if (self.state == .preedit) try self.flushToPreedit() else try self.commit();
                self.asking = .char_code;
            },
            else => return .as_char, // SKK の操作ではない。router が処理するはず
        }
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
            .hiragana, .katakana, .halfwidth => {
                const is_point = self.isHenkanPoint(c);
                const lower: u21 = if (is_point) c + ('a' - 'A') else c;
                if (self.state == .preedit) {
                    if (is_point) try self.beginOkuri(@intCast(lower));
                    try self.typePreedit(lower);
                } else if (is_point) {
                    try self.beginPreedit();
                    try self.typePreedit(lower);
                } else try self.feedKana(c, &self.out);
            },
        }
        return .consumed;
    }

    fn typePreedit(self: *Engine, c: u21) Allocator.Error!void {
        self.scratch.clearRetainingCapacity();
        try self.converter.feed(self.gpa, c, self.kanaMode(), &self.scratch);
        const text = self.scratch.items;

        if (self.okuri_started) {
            try self.appendTyped(&self.okuri, text);
            // `っ` の後に子音が残っていれば、続きを待つ
            if (self.okuri.items.len > 0 and self.converter.len == 0) try self.startHenkan();
            return;
        }
        if (self.env.options.auto_start_henkan) {
            const last_start = lastCodepointStart(text);
            if (startsHenkan(text[last_start..]) and self.midashi.items.len + last_start > 0) {
                try self.appendTyped(&self.midashi, text[0..last_start]);
                try self.appendTyped(&self.suffix, text[last_start..]);
                return self.startHenkan();
            }
        }
        try self.appendTyped(&self.midashi, text);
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
            try self.flushKana(&self.midashi);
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

        self.clearCandidates();
        self.numeric = try number.parse(self.candidates.arena.allocator(), self.query_midashi.items);
        for ([_]Tier{ .user, .system }) |tier| {
            try self.search(tier, false);
            if (self.numeric != null) try self.search(tier, true);
        }
        if (self.candidates.items().len == 0) {
            self.asking = .word;
            return;
        }
        self.showFirst();
    }

    fn showFirst(self: *Engine) void {
        self.index = 0;
        self.state = if (self.listStart() == 0) .list else .select;
    }

    fn clearCandidates(self: *Engine) void {
        self.origins = .empty;
        self.numeric = null;
        self.candidates.deinit();
        self.candidates = .init(self.gpa);
    }

    fn search(self: *Engine, tier: Tier, numeric: bool) Allocator.Error!void {
        const arena = self.candidates.arena.allocator();
        var found: dict.Candidates = .init(self.gpa);
        defer found.deinit();
        try self.dictionary().vtable.search(self.dictionary().ptr, tier, self.query(numeric), &found);
        for (found.items()) |c| {
            const words: []const []const u8 = if (numeric)
                try number.expand(arena, c.word, self.numeric.?.numbers, self.lookup())
            else
                &.{c.word};
            for (words) |word| try self.addCandidate(word, c, if (numeric) .numeric else .plain);
        }
    }

    fn addCandidate(self: *Engine, word: []const u8, raw: dict.Candidate, kind: @FieldType(Origin, "kind")) Allocator.Error!void {
        const arena = self.candidates.arena.allocator();
        const before = self.candidates.items().len;
        // 先に足しておけば、途中で失敗しても数がずれない
        try self.origins.append(arena, .{
            .raw = .{ .word = try arena.dupe(u8, raw.word), .annotation = try arena.dupe(u8, raw.annotation) },
            .kind = kind,
        });
        errdefer _ = self.origins.pop();
        try self.candidates.add(.{ .word = word, .annotation = raw.annotation });
        if (self.candidates.items().len == before) _ = self.origins.pop(); // 同じ語があった
    }

    fn lookup(self: *Engine) number.Lookup {
        return .{ .context = self, .find = lookupNumber };
    }

    fn lookupNumber(ptr: *anyopaque, arena: Allocator, digits: []const u8) Allocator.Error![]const []const u8 {
        const self: *Engine = @ptrCast(@alignCast(ptr));
        var found: dict.Candidates = .init(arena);
        for ([_]Tier{ .user, .system }) |tier| {
            try self.dictionary().vtable.search(self.dictionary().ptr, tier, .{ .section = .okuri_nasi, .midashi = digits }, &found);
        }
        const words = try arena.alloc([]const u8, found.items().len);
        for (words, found.items()) |*word, c| word.* = c.word;
        return words;
    }

    fn learnCurrent(self: *Engine) Allocator.Error!void {
        const d = self.dictionary();
        const origin = self.origins.items[self.index];
        if (origin.kind == .generated) return;
        try d.vtable.learn(d.ptr, self.query(origin.kind == .numeric), origin.raw);
    }

    /// 今日の日付を候補にして▼に入る。■から呼ぶ
    fn startDate(self: *Engine, today: date.Date) Allocator.Error!void {
        self.clearCandidates();
        for (try date.candidates(self.candidates.arena.allocator(), today)) |word| {
            try self.addCandidate(word, .{ .word = word, .annotation = "" }, .generated);
        }
        if (self.candidates.items().len == 0) return;
        // 候補を戻しきったら、打ったのと同じ▽になる
        inline for (.{ "midashi", "query_midashi" }) |name| {
            @field(self, name).clearRetainingCapacity();
            try @field(self, name).appendSlice(self.gpa, "today");
        }
        self.query_okuri.clearRetainingCapacity();
        self.showFirst();
    }

    /// ▽の見出しを、前に使った見出しで置き換える
    fn complete(self: *Engine, step: enum { first, next, previous }) Allocator.Error!void {
        self.completing = true;
        if (step == .first) {
            self.completion_list = &.{};
            _ = self.completions.reset(.retain_capacity);
            if (self.okuri_started) {
                self.notice = .no_completion;
                return;
            }
            try self.flushToPreedit();
            self.completion_list = try self.findCompletions();
        }
        const index = switch (step) {
            .first => 0,
            .next => self.completion_index + 1,
            .previous => if (self.completion_index > 0) self.completion_index - 1 else self.completion_list.len,
        };
        if (index >= self.completion_list.len) {
            self.notice = .no_completion;
            return;
        }
        self.completion_index = index;
        self.midashi.clearRetainingCapacity();
        try self.appendKana(&self.midashi, self.completion_list[index]);
    }

    fn findCompletions(self: *Engine) Allocator.Error![]const []const u8 {
        const arena = self.completions.allocator();
        var typed: std.ArrayList(u8) = .empty;
        defer typed.deinit(self.gpa);
        try self.appendSearchForm(&typed, self.midashi.items);
        const key = try number.parse(arena, typed.items);
        const prefix = if (key) |k| k.midashi else typed.items;
        var found: std.ArrayList([]const u8) = .empty;
        try self.dictionary().vtable.complete(self.dictionary().ptr, arena, prefix, &found);

        var out: std.ArrayList([]const u8) = .empty;
        for (found.items) |midashi| {
            if (!std.mem.startsWith(u8, midashi, prefix)) continue;
            const rest = midashi[prefix.len..];
            // 続きに数が要るものは、このままでは変換できない
            if (std.mem.indexOfScalar(u8, rest, '#') != null) continue;
            if (self.abbrev and !isAscii(rest)) continue;
            try out.append(arena, try std.mem.concat(arena, u8, &.{ typed.items, rest }));
        }
        return out.items;
    }

    fn next(self: *Engine) Allocator.Error!void {
        const step = if (self.state == .list) self.pageSize() else 1;
        if (self.index + step >= self.candidates.items().len) {
            self.asking = .word;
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
            .direct => return self.flushKana(&self.out),
            .preedit => {
                try self.flushToPreedit();
                try self.out.appendSlice(self.gpa, self.midashi.items);
            },
            .select, .list => {
                try self.learnCurrent();
                try self.out.appendSlice(self.gpa, self.candidates.items()[self.index].word);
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

    /// ▽なら、見出しを半角カナにして確定する。ほかでは、確定してから、ひらがなと半角カナを切り替える
    fn toggleHalfwidth(self: *Engine) Allocator.Error!void {
        if (self.state == .preedit) {
            try self.flushToPreedit();
            for ([_][]const u8{ self.midashi.items, self.okuri.items }) |text| try kana.appendHalfwidth(self.gpa, &self.out, text);
            return self.reset();
        }
        try self.commit();
        self.mode = if (self.mode == .halfwidth) .hiragana else .halfwidth;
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

    /// numeric なら、数字を `#` に置き換えた見出し
    fn query(self: *const Engine, numeric: bool) dict.Query {
        const okuri = self.query_okuri.items;
        return .{
            .section = if (okuri.len > 0) .okuri_ari else .okuri_nasi,
            .midashi = if (numeric) self.numeric.?.midashi else self.query_midashi.items,
            .okuri = if (okuri.len > 0) okuri else null,
        };
    }

    fn kanaMode(self: *const Engine) kana.Kana {
        return switch (self.mode) {
            .katakana, .halfwidth => .katakana,
            .ascii, .hiragana, .zenkaku => .hiragana,
        };
    }

    /// ローマ字を1字渡し、できたかなを out に足す
    fn feedKana(self: *Engine, c: u21, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (self.mode != .halfwidth) return self.converter.feed(self.gpa, c, self.kanaMode(), out);
        var full: std.ArrayList(u8) = .empty;
        defer full.deinit(self.gpa);
        try self.converter.feed(self.gpa, c, .katakana, &full);
        try kana.appendHalfwidth(self.gpa, out, full.items);
    }

    /// 打ちかけのローマ字を終わらせ、かなになれば out に足す
    fn flushKana(self: *Engine, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (self.mode != .halfwidth) return self.converter.flush(self.gpa, self.kanaMode(), out);
        var full: std.ArrayList(u8) = .empty;
        defer full.deinit(self.gpa);
        try self.converter.flush(self.gpa, .katakana, &full);
        try kana.appendHalfwidth(self.gpa, out, full.items);
    }

    /// `kanaMode` で変換した文字を、今のモードの形で足す
    fn appendTyped(self: *Engine, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
        if (self.mode == .halfwidth) try kana.appendHalfwidth(self.gpa, out, text) else try out.appendSlice(self.gpa, text);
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
        try self.flushKana(target);
    }

    fn appendKana(self: *Engine, out: *std.ArrayList(u8), hiragana: []const u8) Allocator.Error!void {
        if (self.mode == .halfwidth) return kana.appendHalfwidth(self.gpa, out, hiragana);
        switch (self.kanaMode()) {
            .hiragana => try out.appendSlice(self.gpa, hiragana),
            .katakana => try kana.appendKatakana(self.gpa, out, hiragana),
        }
    }

    /// 辞書の見出しはひらがななので、カタカナモードでは直してから探す。
    fn appendSearchForm(self: *Engine, out: *std.ArrayList(u8), text: []const u8) Allocator.Error!void {
        if (self.abbrev) return out.appendSlice(self.gpa, text);
        switch (self.mode) {
            .katakana => try kana.appendHiragana(self.gpa, out, text),
            .halfwidth => try kana.appendHiraganaFromHalfwidth(self.gpa, out, text),
            .ascii, .hiragana, .zenkaku => try out.appendSlice(self.gpa, text),
        }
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

fn isAscii(text: []const u8) bool {
    for (text) |c| if (c >= 0x80) return false;
    return true;
}

/// 末尾の空白を、全角も含めて除く
fn trimSpaces(text: []const u8) []const u8 {
    var rest = text;
    while (true) {
        if (std.mem.endsWith(u8, rest, " ")) {
            rest.len -= 1;
        } else if (std.mem.endsWith(u8, rest, "\u{3000}")) {
            rest.len -= "\u{3000}".len;
        } else return rest;
    }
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
