//! 設定ファイル用の TOML リーダー。
//!
//! TOML 1.0 のうち日付と時刻を除いたものを読む。加えて 1.1 から、文字列の `\e` と `\xHH`、
//! インラインテーブル内の改行と末尾のカンマを受け付ける。
//! 値の意味（型や範囲）の誤りも行番号付きで示せるように、値は行番号を持つ。

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ OutOfMemory, InvalidToml };

/// 配列とインラインテーブルの入れ子の上限。壊れた入力でスタックを使い切らないため。
const max_depth = 64;

/// `error.InvalidToml` のときだけ中身が入る。行と桁は1始まりで、桁は文字単位。
pub const Diagnostic = struct {
    line: u32 = 0,
    column: u32 = 0,
    message: []const u8 = "",
};

pub const Value = struct {
    line: u32,
    /// ファイルの中の位置（バイト）。`key = value` で書かれた値だけが持つ
    span: ?Span = null,
    data: Data,

    pub const Data = union(enum) {
        string: []const u8,
        integer: i64,
        float: f64,
        boolean: bool,
        array: Array,
        table: *Table,
    };
};

pub const Span = struct {
    /// キーの始まり
    key: usize,
    /// 値の始まりと終わり
    start: usize,
    end: usize,
};

pub const Array = struct {
    items: std.ArrayList(Value) = .empty,
    /// `[[name]]` で作られた配列。後から要素を足せる。
    of_tables: bool = false,
};

pub const Table = struct {
    /// 書かれた順に並ぶ。
    entries: std.array_hash_map.String(Value) = .empty,
    origin: Origin,
    /// `[a]` で始まるとき、見出しの直後の位置（バイト）
    body: ?usize = null,

    /// どう作られたか。再定義してよいかの判定に使う。
    const Origin = enum {
        /// `[a.b]` の `a` のように、途中の階層として作られた
        implicit,
        /// `[a]`、`[[a]]`、またはファイルの最上位
        header,
        /// `a.b = 1` の `a`
        dotted,
        /// `{ ... }`。後から変えられない
        inline_table,
    };

    pub fn get(self: *const Table, key: []const u8) ?Value {
        return self.entries.get(key);
    }
};

pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    root: *Table,

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// 結果は `source` を参照しない。読み終えたら `source` を解放してよい。
pub fn parse(gpa: Allocator, source: []const u8, diag: *Diagnostic) Error!Document {
    diag.* = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();

    const a = arena.allocator();
    const root = try newTable(a, .header);
    var parser: Parser = .{ .arena = a, .src = source, .diag = diag, .current = root, .root = root };
    try parser.document();
    return .{ .arena = arena, .root = root };
}

fn newTable(arena: Allocator, origin: Table.Origin) Allocator.Error!*Table {
    const table = try arena.create(Table);
    table.* = .{ .origin = origin };
    return table;
}

/// `"..."` の形で書く。`text` は UTF-8 であること。
pub fn writeString(writer: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    try writer.writeByte('"');
    for (text) |c| switch (c) {
        '"', '\\' => try writer.writeAll(&.{ '\\', c }),
        '\n' => try writer.writeAll("\\n"),
        '\t' => try writer.writeAll("\\t"),
        '\r' => try writer.writeAll("\\r"),
        else => if (std.ascii.isControl(c)) {
            try writer.print("\\u{X:0>4}", .{c});
        } else try writer.writeByte(c),
    };
    try writer.writeByte('"');
}

const Key = struct {
    text: []const u8,
    pos: usize,
};

const Parser = struct {
    arena: Allocator,
    src: []const u8,
    pos: usize = 0,
    line: u32 = 1,
    depth: u32 = 0,
    diag: *Diagnostic,
    root: *Table,
    /// 直近の見出しが指すテーブル
    current: *Table,

    // ---- エラー ----

    fn fail(self: *Parser, message: []const u8) Error {
        return self.failAt(self.pos, message);
    }

    fn failAt(self: *Parser, pos: usize, message: []const u8) Error {
        const before = self.src[0..pos];
        const line_start = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |i| i + 1 else 0;
        var column: u32 = 1;
        for (before[line_start..]) |c| {
            if (c & 0xC0 != 0x80) column += 1; // UTF-8 の2バイト目以降は数えない
        }
        self.diag.* = .{
            .line = @intCast(std.mem.count(u8, before, "\n") + 1),
            .column = column,
            .message = message,
        };
        return error.InvalidToml;
    }

    // ---- 字句 ----

    fn peek(self: *const Parser) ?u8 {
        return if (self.pos < self.src.len) self.src[self.pos] else null;
    }

    fn startsWith(self: *const Parser, prefix: []const u8) bool {
        return std.mem.startsWith(u8, self.src[self.pos..], prefix);
    }

    fn eat(self: *Parser, c: u8) bool {
        if (self.peek() != c) return false;
        self.pos += 1;
        return true;
    }

    fn eatNewline(self: *Parser) bool {
        if (self.startsWith("\r\n")) {
            self.pos += 2;
        } else if (self.startsWith("\n")) {
            self.pos += 1;
        } else return false;
        self.line += 1;
        return true;
    }

    fn skipSpaces(self: *Parser) void {
        while (self.peek()) |c| switch (c) {
            ' ', '\t' => self.pos += 1,
            else => return,
        };
    }

    /// 改行の手前で止まる。
    fn skipComment(self: *Parser) Error!void {
        if (!self.eat('#')) return;
        while (self.peek()) |c| {
            if (c == '\n' or self.startsWith("\r\n")) return;
            if (isForbiddenControl(c)) return self.fail("コメントに制御文字は書けません");
            self.pos += 1;
        }
    }

    /// 配列とインラインテーブルの中で、空白、改行、コメントを飛ばす。
    fn skipTrivia(self: *Parser) Error!void {
        while (true) {
            self.skipSpaces();
            try self.skipComment();
            if (!self.eatNewline()) return;
        }
    }

    // ---- 文書 ----

    fn document(self: *Parser) Error!void {
        try self.checkUtf8();
        if (self.startsWith("\u{FEFF}")) self.pos += 3;

        while (true) {
            self.skipSpaces();
            const c = self.peek() orelse return;
            switch (c) {
                '#', '\r', '\n' => {},
                '[' => try self.header(),
                else => try self.keyValue(self.current),
            }
            self.skipSpaces();
            try self.skipComment();
            if (self.peek() != null and !self.eatNewline()) {
                return self.fail("行の終わりに余分な文字があります");
            }
        }
    }

    fn checkUtf8(self: *Parser) Error!void {
        var i: usize = 0;
        while (i < self.src.len) {
            const len = std.unicode.utf8ByteSequenceLength(self.src[i]) catch 0;
            if (len == 0 or i + len > self.src.len or
                !std.unicode.utf8ValidateSlice(self.src[i..][0..len]))
            {
                return self.failAt(i, "UTF-8 として読めません");
            }
            i += len;
        }
    }

    fn header(self: *Parser) Error!void {
        self.pos += 1;
        const is_array = self.eat('[');
        const keys = try self.dottedKey();
        if (!self.eat(']') or (is_array and !self.eat(']'))) {
            return self.fail(if (is_array) "見出しを閉じる ]] がありません" else "見出しを閉じる ] がありません");
        }

        var table = self.root;
        for (keys[0 .. keys.len - 1]) |key| table = try self.enterForHeader(table, key);

        const last = keys[keys.len - 1];
        const entry = try table.entries.getOrPut(self.arena, last.text);
        if (is_array) {
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .line = self.line, .data = .{ .array = .{ .of_tables = true } } };
            }
            switch (entry.value_ptr.data) {
                .array => |*array| if (array.of_tables) {
                    self.current = try newTable(self.arena, .header);
                    try array.items.append(self.arena, .{
                        .line = self.line,
                        .data = .{ .table = self.current },
                    });
                    return;
                },
                else => {},
            }
            return self.failAt(last.pos, "同じ名前がすでに別の形で定義されています");
        }

        if (!entry.found_existing) {
            self.current = try newTable(self.arena, .header);
            self.current.body = self.pos;
            entry.value_ptr.* = .{ .line = self.line, .data = .{ .table = self.current } };
            return;
        }
        switch (entry.value_ptr.data) {
            .table => |existing| if (existing.origin == .implicit) {
                existing.origin = .header;
                existing.body = self.pos;
                entry.value_ptr.line = self.line;
                self.current = existing;
                return;
            },
            else => {},
        }
        return self.failAt(last.pos, "同じ名前がすでに定義されています");
    }

    /// 見出しの途中の階層をたどる。なければ作る。
    fn enterForHeader(self: *Parser, table: *Table, key: Key) Error!*Table {
        const entry = try table.entries.getOrPut(self.arena, key.text);
        if (!entry.found_existing) {
            const child = try newTable(self.arena, .implicit);
            entry.value_ptr.* = .{ .line = self.line, .data = .{ .table = child } };
            return child;
        }
        switch (entry.value_ptr.data) {
            .table => |child| if (child.origin != .inline_table) return child,
            .array => |array| if (array.of_tables) {
                return array.items.items[array.items.items.len - 1].data.table;
            },
            else => {},
        }
        return self.failAt(key.pos, "すでに値が定義されているので、下の階層を作れません");
    }

    fn keyValue(self: *Parser, base: *Table) Error!void {
        const line = self.line;
        const key_start = self.pos;
        const keys = try self.dottedKey();
        if (!self.eat('=')) return self.fail("キーの後に = がありません");
        self.skipSpaces();
        const start = self.pos;
        var parsed = try self.value();
        parsed.line = line;
        parsed.span = .{ .key = key_start, .start = start, .end = self.pos };

        var table = base;
        for (keys[0 .. keys.len - 1]) |key| {
            const entry = try table.entries.getOrPut(self.arena, key.text);
            if (!entry.found_existing) {
                const child = try newTable(self.arena, .dotted);
                entry.value_ptr.* = .{ .line = line, .data = .{ .table = child } };
                table = child;
                continue;
            }
            switch (entry.value_ptr.data) {
                .table => |child| if (child.origin == .dotted) {
                    table = child;
                    continue;
                },
                else => {},
            }
            return self.failAt(key.pos, "すでに定義されているので、ここでは足せません");
        }

        const last = keys[keys.len - 1];
        const entry = try table.entries.getOrPut(self.arena, last.text);
        if (entry.found_existing) return self.failAt(last.pos, "同じキーがすでに定義されています");
        entry.value_ptr.* = parsed;
    }

    /// 前後の空白も読み飛ばす。結果は1つ以上。
    fn dottedKey(self: *Parser) Error![]const Key {
        var keys: std.ArrayList(Key) = .empty;
        while (true) {
            self.skipSpaces();
            const start = self.pos;
            const text = switch (self.peek() orelse return self.fail("キーがありません")) {
                '"' => try self.basicString(),
                '\'' => try self.literalString(),
                else => blk: {
                    while (self.peek()) |c| {
                        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') break;
                        self.pos += 1;
                    }
                    if (self.pos == start) {
                        return self.fail("キーに使えない文字です（記号や日本語のキーは \" で囲みます）");
                    }
                    break :blk try self.arena.dupe(u8, self.src[start..self.pos]);
                },
            };
            try keys.append(self.arena, .{ .text = text, .pos = start });
            self.skipSpaces();
            if (!self.eat('.')) return keys.items;
        }
    }

    // ---- 値 ----

    fn value(self: *Parser) Error!Value {
        const line = self.line;
        const c = self.peek() orelse return self.fail("値がありません");
        const data: Value.Data = switch (c) {
            '"' => .{ .string = if (self.startsWith("\"\"\""))
                try self.multilineString('"')
            else
                try self.basicString() },
            '\'' => .{ .string = if (self.startsWith("'''"))
                try self.multilineString('\'')
            else
                try self.literalString() },
            '[' => .{ .array = try self.arrayValue() },
            '{' => .{ .table = try self.inlineTable() },
            '\r', '\n', '#' => return self.fail("値がありません"),
            else => try self.scalar(),
        };
        return .{ .line = line, .data = data };
    }

    fn enterNested(self: *Parser) Error!void {
        if (self.depth == max_depth) return self.fail("入れ子が深すぎます");
        self.depth += 1;
        self.pos += 1; // 開き括弧
    }

    fn arrayValue(self: *Parser) Error!Array {
        try self.enterNested();
        defer self.depth -= 1;
        var array: Array = .{};
        while (true) {
            try self.skipTrivia();
            if (self.eat(']')) return array;
            try array.items.append(self.arena, try self.value());
            try self.skipTrivia();
            if (self.eat(',')) continue;
            if (self.eat(']')) return array;
            return self.fail("配列に , か ] がありません");
        }
    }

    fn inlineTable(self: *Parser) Error!*Table {
        try self.enterNested();
        defer self.depth -= 1;
        const table = try newTable(self.arena, .inline_table);
        while (true) {
            try self.skipTrivia();
            if (self.eat('}')) return table;
            try self.keyValue(table);
            try self.skipTrivia();
            if (self.eat(',')) continue;
            if (self.eat('}')) return table;
            return self.fail("インラインテーブルに , か } がありません");
        }
    }

    fn scalar(self: *Parser) Error!Value.Data {
        const start = self.pos;
        while (self.peek()) |c| {
            if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "+-_.:", c) == null) break;
            self.pos += 1;
        }
        const token = self.src[start..self.pos];
        if (std.mem.eql(u8, token, "true")) return .{ .boolean = true };
        if (std.mem.eql(u8, token, "false")) return .{ .boolean = false };
        if (looksLikeDateTime(token)) return self.failAt(start, "日付と時刻には対応していません");
        return try self.number(token) orelse
            self.failAt(start, "値として読めません（文字列は \" で囲みます）");
    }

    /// 数として読めなければ null。
    fn number(self: *Parser, token: []const u8) Error!?Value.Data {
        if (token.len == 0) return null;
        const signed = token[0] == '+' or token[0] == '-';
        const body = token[@intFromBool(signed)..];
        if (std.mem.eql(u8, body, "inf")) {
            const inf = std.math.inf(f64);
            return .{ .float = if (token[0] == '-') -inf else inf };
        }
        if (std.mem.eql(u8, body, "nan")) return .{ .float = std.math.nan(f64) };

        // `_` は数字と数字の間にだけ置ける
        var plain: std.ArrayList(u8) = .empty;
        for (token, 0..) |c, i| {
            if (c != '_') {
                try plain.append(self.arena, c);
                continue;
            }
            if (i == 0 or i + 1 == token.len or
                !std.ascii.isHex(token[i - 1]) or !std.ascii.isHex(token[i + 1])) return null;
        }
        const text = plain.items;
        const digits = text[@intFromBool(signed)..];
        const start = self.pos - token.len;

        if (digits.len > 2 and digits[0] == '0') {
            const base: ?u8 = switch (digits[1]) {
                'x' => 16,
                'o' => 8,
                'b' => 2,
                else => null,
            };
            if (base) |b| {
                if (signed) return null;
                // parseInt は先頭の符号を許すので、先に数字だけか確かめる
                for (digits[2..]) |c| _ = std.fmt.charToDigit(c, b) catch return null;
                const n = std.fmt.parseInt(i64, digits[2..], b) catch
                    return self.failAt(start, "整数が大きすぎます");
                return .{ .integer = n };
            }
        }

        // 10進: 整数部 [ . 小数部 ] [ e 指数 ]
        var i: usize = countDigits(digits);
        if (i == 0 or (i > 1 and digits[0] == '0')) return null;
        if (i == digits.len) {
            const n = std.fmt.parseInt(i64, text, 10) catch
                return self.failAt(start, "整数が大きすぎます");
            return .{ .integer = n };
        }
        if (digits[i] == '.') {
            const n = countDigits(digits[i + 1 ..]);
            if (n == 0) return null;
            i += 1 + n;
        }
        if (i < digits.len and (digits[i] == 'e' or digits[i] == 'E')) {
            i += 1;
            if (i < digits.len and (digits[i] == '+' or digits[i] == '-')) i += 1;
            const n = countDigits(digits[i..]);
            if (n == 0) return null;
            i += n;
        }
        if (i != digits.len) return null;
        return .{ .float = std.fmt.parseFloat(f64, text) catch return null };
    }

    // ---- 文字列 ----

    fn literalString(self: *Parser) Error![]const u8 {
        const open = self.pos;
        self.pos += 1;
        const start = self.pos;
        while (self.peek()) |c| {
            if (c == '\'') {
                self.pos += 1;
                return self.arena.dupe(u8, self.src[start .. self.pos - 1]);
            }
            if (c == '\n' or c == '\r') break;
            if (isForbiddenControl(c)) return self.fail("文字列に制御文字は書けません");
            self.pos += 1;
        }
        return self.failAt(open, "文字列が閉じていません");
    }

    fn basicString(self: *Parser) Error![]const u8 {
        const open = self.pos;
        self.pos += 1;
        var out: std.ArrayList(u8) = .empty;
        while (self.peek()) |c| {
            switch (c) {
                '"' => {
                    self.pos += 1;
                    return out.items;
                },
                '\n', '\r' => break,
                '\\' => try self.escape(&out),
                else => {
                    if (isForbiddenControl(c)) return self.fail("文字列に制御文字は書けません（\\xHH を使います）");
                    try out.append(self.arena, c);
                    self.pos += 1;
                },
            }
        }
        return self.failAt(open, "文字列が閉じていません");
    }

    /// `"""` と `'''`。改行は LF に揃える。
    fn multilineString(self: *Parser, quote: u8) Error![]const u8 {
        const open = self.pos;
        self.pos += 3;
        _ = self.eatNewline(); // 開いた直後の改行は含めない
        var out: std.ArrayList(u8) = .empty;
        while (self.peek()) |c| {
            if (c == quote) {
                var run: usize = 0;
                while (self.eat(quote)) run += 1;
                // 閉じる3つの直前に、引用符そのものを2つまで置ける
                if (run > 5) return self.fail("引用符が多すぎます");
                try out.appendNTimes(self.arena, quote, if (run >= 3) run - 3 else run);
                if (run >= 3) return out.items;
            } else if (self.eatNewline()) {
                try out.append(self.arena, '\n');
            } else if (c == '\\' and quote == '"') {
                if (!self.eatLineContinuation()) try self.escape(&out);
            } else {
                if (isForbiddenControl(c)) return self.fail("文字列に制御文字は書けません");
                try out.append(self.arena, c);
                self.pos += 1;
            }
        }
        return self.failAt(open, "文字列が閉じていません");
    }

    /// 行末の `\`。次に文字が現れるまでの空白と改行を捨てる。
    fn eatLineContinuation(self: *Parser) bool {
        const start = self.pos;
        self.pos += 1;
        self.skipSpaces();
        if (!self.eatNewline()) {
            self.pos = start;
            return false;
        }
        while (true) {
            self.skipSpaces();
            if (!self.eatNewline()) return true;
        }
    }

    fn escape(self: *Parser, out: *std.ArrayList(u8)) Error!void {
        const start = self.pos;
        self.pos += 1;
        const c = self.peek() orelse return self.failAt(start, "文字列が閉じていません");
        self.pos += 1;
        const hex_len: usize = switch (c) {
            'x' => 2,
            'u' => 4,
            'U' => 8,
            else => {
                const byte: u8 = switch (c) {
                    'b' => 0x08,
                    't' => '\t',
                    'n' => '\n',
                    'f' => 0x0C,
                    'r' => '\r',
                    'e' => 0x1B,
                    '"', '\\' => c,
                    else => return self.failAt(start, "知らないエスケープです（\\ そのものは \\\\ と書きます）"),
                };
                return out.append(self.arena, byte);
            },
        };

        var code: u32 = 0;
        for (0..hex_len) |_| {
            const digit = std.fmt.charToDigit(self.peek() orelse 0, 16) catch
                return self.failAt(start, "16進数の桁が足りません");
            code = code << 4 | digit;
            self.pos += 1;
        }
        var buf: [4]u8 = undefined;
        const code_point = std.math.cast(u21, code) orelse
            return self.failAt(start, "Unicode の範囲外です");
        const len = std.unicode.utf8Encode(code_point, &buf) catch
            return self.failAt(start, "Unicode の範囲外です");
        try out.appendSlice(self.arena, buf[0..len]);
    }
};

fn isForbiddenControl(c: u8) bool {
    return c != '\t' and std.ascii.isControl(c);
}

fn countDigits(text: []const u8) usize {
    for (text, 0..) |c, i| if (!std.ascii.isDigit(c)) return i;
    return text.len;
}

fn looksLikeDateTime(token: []const u8) bool {
    const n = countDigits(token);
    if (n == token.len) return false;
    return (n == 4 and token[n] == '-') or (n == 2 and token[n] == ':');
}

// ---- テスト ----

const testing = std.testing;

fn expectFailure(source: []const u8, line: u32, column: u32) !void {
    var diag: Diagnostic = .{};
    if (parse(testing.allocator, source, &diag)) |ok| {
        var doc = ok;
        doc.deinit();
        std.debug.print("誤りにならなかった: {s}\n", .{source});
        return error.TestUnexpectedResult;
    } else |err| try testing.expectEqual(error.InvalidToml, err);
    errdefer std.debug.print("入力: {s}\n{d}:{d}: {s}\n", .{ source, diag.line, diag.column, diag.message });
    try testing.expectEqual(line, diag.line);
    try testing.expectEqual(column, diag.column);
    try testing.expect(diag.message.len > 0);
}

fn expectString(expected: []const u8, source: []const u8) !void {
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator, source, &diag);
    defer doc.deinit();
    try testing.expectEqualStrings(expected, doc.root.get("v").?.data.string);
}

fn expectFloat(expected: f64, source: []const u8) !void {
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator, source, &diag);
    defer doc.deinit();
    try testing.expectEqual(expected, doc.root.get("v").?.data.float);
}

fn expectInteger(expected: i64, source: []const u8) !void {
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator, source, &diag);
    defer doc.deinit();
    try testing.expectEqual(expected, doc.root.get("v").?.data.integer);
}

/// CLAUDE.md 8章の例を縮めたもの
const sample =
    \\[font]
    \\family = ""                 # 空なら環境の既定
    \\fallback = []
    \\size = 12.0
    \\
    \\[terminal]
    \\scrollback = 10_000
    \\
    \\[skk]
    \\dictionaries = ["~/.skk/SKK-JISYO.L"]
    \\egg_like_newline = false
    \\
    \\[skk.romaji]
    \\"z." = "…"
    \\
    \\[keys.global]
    \\"ctrl+shift+c" = "copy"
    \\"ctrl+shift+j" = { action = "send_text", text = "\n" }
    \\
    \\[keys.skk.henkan]
    \\"space" = "skk.next_candidate"
    \\
;

test "設定ファイルの例" {
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator, sample, &diag);
    defer doc.deinit();

    const font = doc.root.get("font").?.data.table;
    try testing.expectEqualStrings("", font.get("family").?.data.string);
    try testing.expectEqual(0, font.get("fallback").?.data.array.items.items.len);
    try testing.expectEqual(12.0, font.get("size").?.data.float);
    try testing.expectEqual(4, font.get("size").?.line);

    try testing.expectEqual(10000, doc.root.get("terminal").?.data.table.get("scrollback").?.data.integer);

    const skk = doc.root.get("skk").?.data.table;
    try testing.expectEqualStrings(
        "~/.skk/SKK-JISYO.L",
        skk.get("dictionaries").?.data.array.items.items[0].data.string,
    );
    try testing.expectEqual(false, skk.get("egg_like_newline").?.data.boolean);
    try testing.expectEqualStrings("…", skk.get("romaji").?.data.table.get("z.").?.data.string);

    const keys = doc.root.get("keys").?.data.table;
    const global = keys.get("global").?.data.table;
    try testing.expectEqualStrings("ctrl+shift+c", global.entries.keys()[0]);
    const send = global.get("ctrl+shift+j").?;
    try testing.expectEqual(18, send.line);
    try testing.expectEqualStrings("\n", send.data.table.get("text").?.data.string);
    try testing.expect(keys.get("skk").?.data.table.get("henkan") != null);
}

test "空の入力、BOM、CRLF、末尾の改行なし" {
    try expectString("a", "\u{FEFF}v = 'a'\r\n# c\r\n");
    try expectString("a", "\r\n\r\nv = 'a'");
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator, "", &diag);
    defer doc.deinit();
    try testing.expectEqual(0, doc.root.entries.count());
}

test "文字列" {
    try expectString("a\t\"\\\x1b[A\x01あ😀", "v = \"a\\t\\\"\\\\\\e[A\\x01\\u3042\\U0001F600\"");
    try expectString("C:\\n", "v = 'C:\\n'");
    try expectString("a\nb", "v = \"\"\"\r\na\r\nb\"\"\"");
    try expectString("ab", "v = \"\"\"a\\  \n\n   b\"\"\"");
    try expectString("a\"\"b\"\"", "v = \"\"\"a\"\"b\"\"\"\"\"");
    try expectString("\\e'", "v = '''\\e''''");
    try expectString("", "v = \"\"\"\"\"\"");
}

test "文字列の誤り" {
    try expectFailure("a = 1\nv = \"abc\nb = 2", 2, 5);
    try expectFailure("v = 'abc", 1, 5);
    try expectFailure("v = \"\"\"abc\n\n", 1, 5);
    try expectFailure("v = \"あ\\q\"", 1, 7);
    try expectFailure("v = \"\\uD800\"", 1, 6);
    try expectFailure("v = \"\\UFFFFFFFF\"", 1, 6);
    try expectFailure("v = \"\\u12\"", 1, 6);
    try expectFailure("v = \"\x01\"", 1, 6);
    try expectFailure("v = \"\\", 1, 6);
    try expectFailure("a = 1\nv = \"\xff\"", 2, 6);
    try expectFailure("v = \"\xe3\x81", 1, 6);
}

test "数" {
    try expectInteger(-17, "v = -17");
    try expectInteger(0, "v = +0");
    try expectInteger(0xdeadbeef, "v = 0xDEAD_beef");
    try expectInteger(0o755, "v = 0o755");
    try expectInteger(5, "v = 0b101");
    try expectInteger(std.math.maxInt(i64), "v = 9223372036854775807");
    try expectInteger(std.math.minInt(i64), "v = -9223372036854775808");
    try expectFloat(-0.5, "v = -0.5");
    try expectFloat(1e6, "v = 1e6");
    try expectFloat(1250.0, "v = 1.2_5E+3");
    try expectFloat(-std.math.inf(f64), "v = -inf");
}

test "数の誤り" {
    for ([_][]const u8{
        "012",                 "1__2", "_1",         "1_",       "1.",    ".5",    "1.e3", "1e",   "0x",
        "+0x1",                "0x-1", "0b2",        "1.2.3",    "--1",   "+",     "abc",  "1_.2", "True",
        "9223372036854775808", "0o_7", "1979-05-27", "07:32:00", "0x1.8", "1e+-2",
    }) |text| {
        var buf: [64]u8 = undefined;
        try expectFailure(try std.fmt.bufPrint(&buf, "v = {s}", .{text}), 1, 5);
    }
}

test "配列とインラインテーブル" {
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator,
        \\v = [ # コメント
        \\  1,
        \\  [2, 'x'],
        \\]
        \\t = { a.b = 1, a.c = 2,
        \\  d = {},
        \\}
    , &diag);
    defer doc.deinit();
    const v = doc.root.get("v").?.data.array.items.items;
    try testing.expectEqual(2, v.len);
    try testing.expectEqual(3, v[1].line);
    try testing.expectEqualStrings("x", v[1].data.array.items.items[1].data.string);
    const t = doc.root.get("t").?.data.table;
    try testing.expectEqual(2, t.get("a").?.data.table.get("c").?.data.integer);
    try testing.expectEqual(6, t.get("d").?.line);

    try expectFailure("v = [1 2]", 1, 8);
    try expectFailure("v = [,]", 1, 6);
    try expectFailure("v = {a = 1 b = 2}", 1, 12);
    try expectFailure("v = {a = 1, a = 2}", 1, 13);
    try expectFailure("v = [1,\n", 2, 1);
}

test "入れ子の深さに上限がある" {
    const open: [100_000]u8 = @splat('[');
    const close: [max_depth]u8 = @splat(']');
    try expectFailure("v = " ++ open, 1, 5 + max_depth);
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator, "v = " ++ open[0..max_depth] ++ close, &diag);
    doc.deinit();
}

test "テーブルの配列" {
    var diag: Diagnostic = .{};
    var doc = try parse(testing.allocator,
        \\[[a]]
        \\n = 1
        \\[a.sub]
        \\m = 10
        \\[[a]]
        \\n = 2
    , &diag);
    defer doc.deinit();
    const a = doc.root.get("a").?.data.array.items.items;
    try testing.expectEqual(2, a.len);
    try testing.expectEqual(10, a[0].data.table.get("sub").?.data.table.get("m").?.data.integer);
    try testing.expectEqual(2, a[1].data.table.get("n").?.data.integer);
}

test "定義の順序と再定義" {
    var diag: Diagnostic = .{};
    // 下の階層を先に書いてもよい。ドット付きキーの下に見出しで足してもよい
    var doc = try parse(testing.allocator,
        \\[a.b]
        \\x = 1
        \\[a]
        \\y = 2
        \\c.d = 3
        \\[a.c.e]
        \\z = 4
    , &diag);
    defer doc.deinit();
    const a = doc.root.get("a").?.data.table;
    try testing.expectEqual(1, a.get("b").?.data.table.get("x").?.data.integer);
    try testing.expectEqual(4, a.get("c").?.data.table.get("e").?.data.table.get("z").?.data.integer);

    try expectFailure("a = 1\na = 2", 2, 1);
    try expectFailure("a = 1\n\"a\" = 2", 2, 1);
    try expectFailure("[a]\n[a]", 2, 2);
    try expectFailure("a = 1\n[a.b]", 2, 2);
    try expectFailure("a.b = 1\n[a]", 2, 2);
    try expectFailure("a = {}\n[a.b]", 2, 2);
    try expectFailure("a = {}\na.b = 1", 2, 1);
    try expectFailure("a = []\n[[a]]", 2, 3);
    try expectFailure("[[a]]\n[a]", 2, 2);
    try expectFailure("[a]\n[[a]]", 2, 3);
    try expectFailure("[a.b]\n[a]\nb.c = 1", 3, 1);
}

test "行の形の誤り" {
    try expectFailure("a", 1, 2);
    try expectFailure("a = ", 1, 5);
    try expectFailure("a = # x", 1, 5);
    try expectFailure("a = 1 b = 2", 1, 7);
    try expectFailure("= 1", 1, 1);
    try expectFailure("a. = 1", 1, 4);
    try expectFailure("かな = 1", 1, 1);
    try expectFailure("[a", 1, 3);
    try expectFailure("[]", 1, 2);
    try expectFailure("[[a]", 1, 5);
    try expectFailure("a = 1\rb = 2", 1, 6);
    try expectFailure("# \x00", 1, 3);
}

fn parseAndDiscard(gpa: Allocator, source: []const u8) !void {
    var diag: Diagnostic = .{};
    var doc = parse(gpa, source, &diag) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidToml => {
            try testing.expect(diag.line > 0 and diag.column > 0 and diag.message.len > 0);
            return;
        },
    };
    doc.deinit();
}

test "メモリ確保に失敗しても漏れない" {
    try testing.checkAllAllocationFailures(testing.allocator, parseAndDiscard, .{sample});
}

test "途中で切れた入力や壊れた入力でも落ちない" {
    for (0..sample.len) |len| try parseAndDiscard(testing.allocator, sample[0..len]);

    var prng: std.Random.DefaultPrng = .init(0);
    const random = prng.random();
    const special = "[]{}\"'\\=.,#\n\r\t _-+0xeu\x00\xff";
    for (0..20_000) |_| {
        var buf: [sample.len]u8 = sample.*;
        for (0..random.intRangeAtMost(usize, 1, 8)) |_| {
            buf[random.uintLessThan(usize, buf.len)] = special[random.uintLessThan(usize, special.len)];
        }
        try parseAndDiscard(testing.allocator, &buf);
    }
}

fn fuzzOne(_: void, smith: *testing.Smith) !void {
    var buf: [4096]u8 = undefined;
    const len = smith.slice(&buf);
    try parseAndDiscard(testing.allocator, buf[0..len]);
}

test "ファズ" {
    try testing.fuzz({}, fuzzOne, .{});
}
