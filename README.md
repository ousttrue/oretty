# oretty

日本語入力（SKK）を内蔵したターミナルエミュレータ。Windows と Linux（Wayland）で動く。
OS の IME を使わず、ターミナルだけで日本語を打てる。

- **SKK を内蔵**: 辞書を1つ置けば使える。キーと動作は DDSKK の既定に合わせてある
- **画像の表示**: Kitty Graphics Protocol に対応（アニメーションを除く）。Windows のローカルシェルでも出る
- **タブと画面分割**: 配置と作業フォルダは次に起動したときに戻る
- **キーの割り当て**: 設定ファイルですべて変えられる
- Nerd Font のアイコンを内蔵。色付きの絵文字、Kitty キーボードにも対応

自分用に作っているもので、自分の使い方に合うことを優先している。
Linux は、WSL と、Gentoo の labwc + Noctalia で動作を確かめた。

## 使い始める

ビルド済みの最新版は <https://ousttrue.github.io/oretty/> にある。展開して、中のファイルを同じフォルダに置いたまま使う。
次からは、コマンドパレット（`Ctrl+Shift+P`）の「最新のビルドに更新する」か、設定画面のボタンで最新版に入れ替えられる。自分から通信することはない。

自分でビルドするなら、[Zig 0.17.1](https://ziglang.org/download/) を使う。ほかの依存はリポジトリに入っている。
Linux では Wayland のヘッダーも要る（Ubuntu なら `sudo apt install libwayland-dev`）。

```
zig build -Doptimize=ReleaseSafe
```

`zig-out/bin/` にできる。Windows では `conpty.dll` と `OpenConsole.exe` を `oretty.exe` と同じ場所に置いておくこと（ないと画像が出ない）。

次に、設定ファイルと辞書のフォルダを用意する（自分でビルドしたなら、`zig-out/bin/` の中の `oretty` を使う）。

```
oretty --init
```

SKK の辞書がなければ、取ってくるためのコマンドが表示される。それを実行してから、引数なしで起動する。
Linux では、アイコンとアプリの一覧にも出るように `~/.local/share` に登録する。フォルダを移したら、もう一度実行する。
コマンドパレットの「初期設定をする」でも同じことができ、終わると開き直すか尋ねる。

## SKK の打ち方

起動したときは英字がそのまま入る。**`Ctrl+J` でひらがな**、`l` で英字に戻る。

| 打ちたいもの | キー |
|---|---|
| ひらがな | そのままローマ字で打つ |
| 漢字 | 読みの最初を大文字にし、`Space` で変換。`Kanji` `Space` → 漢字 |
| 送り仮名のある語 | 送り仮名の最初も大文字にする。`KaKu` → 書く |
| 次の候補 / 前の候補 | `Space` / `x` |
| 確定 | `Ctrl+J`、または次の文字をそのまま打つ |
| 取り消し | `Ctrl+G` |
| カタカナ | `q` でひらがなと切り替え。読みを打っている途中なら、その語だけをカタカナにして確定 |
| 見出しの補完 | 読みの途中で `Tab` |

候補がなければ、その場で辞書に登録できる。打った語は覚え、次から先に出る。

`Ctrl+J` は SKK が使うので、シェルへ送るときは `Ctrl+Shift+J` を押す。

## よく使うキー

| 操作 | キー |
|---|---|
| コマンドパレット（操作を探して実行する） | `Ctrl+Shift+P` |
| 四角号碼で漢字を探して入れる（`*12*.4` のように `*` で1桁を伏せられる） | コマンドパレットの「四角号碼で漢字を探して入れる」 |
| 絵文字とアイコンを探して入れる | コマンドパレットの「絵文字やアイコンを探して入れる」 |
| コピー / 貼り付け | `Ctrl+Shift+C` / `Ctrl+Shift+V`、中クリック |
| 新しいタブ / 閉じる | `Ctrl+Shift+T` / `Ctrl+Shift+W` |
| 次のタブ / 前のタブ | `Ctrl+Tab` / `Ctrl+Shift+Tab` |
| 右に分割 / 下に分割 | `Ctrl+Shift+E` / `Ctrl+Shift+O` |
| 分割した枠の間を移る | `Ctrl+Shift+矢印` |
| コピーモード（tmux の vi 風。`Space` で選択、`V` で行、`v` で矩形、`Enter` でコピー、`q` で出る） | `Ctrl+Shift+X` |
| 画面と履歴を検索（`Enter` の後は `n` / `N` で次へ） | `Ctrl+Shift+F` |
| URL を開く（コピーモードでは `u`） | `Ctrl+クリック`。アプリが付けたリンクはクリックだけ |
| 文字を大きく / 小さく | `Ctrl+=` / `Ctrl+-` |
| 履歴をさかのぼる / 進む | `Shift+PageUp` / `Shift+PageDown` |

ドラッグ（文字から文字まで）、ダブルクリック（単語）、トリプルクリック（行）で選ぶと、コピーモードに入る。右上の札を押すと、文字選択と矩形選択が切り替わる。隣のボタンで、コピーして終わるか、やめる。
コピーモードの間は、使えるキーを画面の端に出す。狭いときは、よく使うものだけになる。一覧に隠れた行を見たいときは、`i` か右上の「キー」で一覧を隠す。
履歴を見ている間に右端に出るスクロールバーは、引いて動かせる。
マウスを使うアプリの中でも、Shift を押しながらドラッグすれば選べる。貼り付けも、Shift を押しながら中クリックする。

### シェルの設定

シェルが知らせると使える機能が2つある。

- **作業フォルダ**（OSC 7 か OSC 9;9）: 新しいタブと分割が、今のタブと同じフォルダで開く。次に起動したときも、タブごとに元のフォルダで開く。
- **プロンプトの目印**（OSC 133）: コピーモードの `[` と `]` で前後のプロンプトへ飛び、`O` で直前のコマンドの出力を選ぶ。コマンドパレットからも使える。

作業フォルダを SSH の先のシェルでも知らせると、接続先によってタブの配色と印を変えられる（下の「場所で見た目を変える」）。

fish は何もしなくても知らせる（目印は 4.0 から）。ほかのシェルでは、設定ファイルの最後に次のように書く。

```sh
# ~/.bashrc
PROMPT_COMMAND='printf "\033]7;file://%s%s\033\\" "$HOSTNAME" "${PWD//%/%25}"'"${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
PS1='\[\e]133;A\e\\\]'"$PS1"'\[\e]133;B\e\\\]'
PS0='\e]133;C\e\\'"$PS0"
# ~/.zshrc
autoload -Uz add-zsh-hook
oretty_cwd() { printf '\033]7;file://%s%s\033\\' "$HOST" "${PWD//\%/%25}" }
oretty_output() { printf '\033]133;C\033\\' }
add-zsh-hook precmd oretty_cwd
add-zsh-hook preexec oretty_output
PS1=$'%{\e]133;A\e\\%}'"$PS1"$'%{\e]133;B\e\\%}'
```

```powershell
# $PROFILE
$oretty_prompt = $function:prompt
function prompt {
    $text = -join (& $oretty_prompt)
    $e = [char]27
    "$e]133;A$e\$text$e]9;9;$($PWD.ProviderPath)$e\$e]133;B$e\"
}
```

### 場所で見た目を変える

`config.toml` に書くと、フォルダ、SSH の先、題名によって、タブの配色を変え、タブ名の前に印を出す。上から順に見て、最初に合ったものを使う。

```toml
[[rules]]
host = "prod-*"             # SSH の先。先のシェルに、作業フォルダを知らせる設定が要る
scheme = "dracula"
mark = "🔥"                 # 絵文字なら1文字、半角なら2文字まで

[[rules]]
cwd = "~/work/client-a"     # その下のフォルダにも合う
mark = "🍎"
```

そのときだけ変えるなら、コマンドパレットの「このタブだけの配色を選ぶ」を使う。詳しくは[設定の説明](https://ousttrue.github.io/oretty/config.html#rules)にある。

## 設定

| | 設定ファイル |
|---|---|
| Windows | `%APPDATA%\oretty\config.toml` |
| Linux | `~/.config/oretty/config.toml` |

`--init` で作ったファイルには、全項目と全キーが既定値のまま、コメントで入っている。行頭の `#` を外して値を変え、保存するとすぐに反映される。
`Ctrl+,` で設定画面が開く。変えるとすぐ反映され、このファイルに保存される。キーは、コマンドパレットで操作の右のキーを押す（または `F2`）と変えられる。
全項目の説明は <https://ousttrue.github.io/oretty/config.html>、全操作の説明は <https://ousttrue.github.io/oretty/commands.html> にある。
対応しているエスケープシーケンスは <https://ousttrue.github.io/oretty/notes.html> にまとめてある。
tombi や taplo などの言語サーバーでは、先頭に次の行があると補完と検査が使える（`--init` で作ったファイルには入っている。下を1行空ける）。

```toml
#:schema https://ousttrue.github.io/oretty/config.schema.json
```

`oretty --dump-config` で、今の設定をすべて書き出せる。

## ライセンス

[MIT](LICENSE)。同梱しているソフトウェアのライセンスは [third_party/LICENSES.md](third_party/LICENSES.md) にある。
実行ファイルを人に渡すときは、`zig-out/licenses/` も一緒に渡すこと。

設計は [CLAUDE.md](CLAUDE.md) にまとめてある。
