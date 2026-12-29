#!/bin/sh
# 配布用にビルドし、ダウンロードのページと一緒にまとめる。Linux で動かす。
#   tools/pages.sh <出力フォルダ>
# 要るもの: zig, python3, libwayland-dev
set -eu

out=${1:?出力フォルダを指定してください}
if [ -e "$out" ]; then
    echo "すでにあります: $out" >&2
    exit 1
fi
cd "$(dirname "$0")/.."
version=$(sed -n 's/^ *\.version = "\(.*\)",.*/\1/p' build.zig.zon)
commit=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
date=$(date -u '+%Y-%m-%d %H:%M UTC')
work=$(mktemp -d)
mkdir -p "$out"
out=$(cd "$out" && pwd)

# CPU と glibc を固定する。何も指定しないと、ビルドした機械でしか動かないものになりうる
mkdir "$work/wayland"
cp /usr/include/wayland-*.h "$work/wayland/"
# 時間のほとんどがここなので、並べて動かす。どちらかが失敗したら止まる
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-gnu.2.31 -Dwayland-headers="$work/wayland" --prefix "$work/linux/oretty" &
linux=$!
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-windows-gnu --prefix "$work/windows/oretty" &
windows=$!
wait $linux
wait $windows

# 設定とコマンドの説明、実装ノート。アイコンと見た目も一緒に出る。ビルドしたものと同じソースから作る
zig build config-doc --prefix "$work/doc"
cp "$work/doc/"* "$out/"

# 動いている oretty が、新しい版があるかを知るのにも使う
printf 'oretty %s (%s) %s\n' "$version" "$commit" "$date" > "$out/VERSION.txt"

for os in linux windows; do
    dir=$work/$os/oretty
    mv "$dir/bin/"* "$dir/"
    rmdir "$dir/bin"
    rm -f "$dir/oretty.pdb"
    cp README.md LICENSE "$out/VERSION.txt" "$dir/"
done
tar -C "$work/linux" --owner=0 --group=0 -czf "$out/oretty-linux-x86_64.tar.gz" oretty
(cd "$work/windows" && python3 -m zipfile -c "$out/oretty-windows-x86_64.zip" oretty)
(cd "$out" && sha256sum oretty-linux-x86_64.tar.gz oretty-windows-x86_64.zip > SHA256SUMS.txt)
touch "$out/.nojekyll" # Jekyll を通さず、そのまま公開する

row() { # 名前 ファイル
    size=$(du -k "$out/$2" | cut -f1)
    printf '<a href="%s"><strong>%s</strong><span class="dim">%s、%s KB</span></a>\n' "$2" "$1" "$2" "$size"
}
{
    cat <<HTML
<!DOCTYPE html>
<html lang="ja">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>oretty</title>
<link rel="icon" href="favicon.ico">
<link rel="stylesheet" href="doc.css">
<header>
<a class="home" href="./" aria-current="page"><img src="oretty.svg" alt="" width="28" height="28">oretty</a>
<a href="config.html">設定</a>
<a href="commands.html">コマンド</a>
<a href="notes.html">実装ノート</a>
<a class="github" href="https://github.com/ousttrue/oretty">GitHub</a>
</header>
<main>
<h1><img src="oretty.svg" alt="" width="72" height="72" style="vertical-align: middle"> oretty</h1>
<p>日本語入力（SKK）を内蔵したターミナルエミュレータ。</p>
<h2>最新のビルド</h2>
<p>$version（$commit）、$date</p>
<div class="download">
HTML
    row 'Windows（x64）' oretty-windows-x86_64.zip
    row 'Linux（x86_64、Wayland）' oretty-linux-x86_64.tar.gz
    cat <<'HTML'
</div>
<p><a href="SHA256SUMS.txt">SHA-256</a></p>
<h2>使い始める</h2>
<ol>
<li>展開して、中のファイルを同じフォルダに置いたままにする</li>
<li><code>oretty --init</code> を実行し、表示されたコマンドで SKK の辞書を置く</li>
<li><code>oretty</code> を起動し、<kbd>Ctrl+J</kbd> でかな入力に切り替える</li>
<li>操作は、<kbd>Ctrl+Shift+P</kbd> のコマンドパレットから探せる</li>
</ol>
<h2>説明</h2>
<ul>
<li><a href="config.html">設定</a>: ファイルの場所と書式、全項目、既定のキー</li>
<li><a href="commands.html">コマンド</a>: 全操作の説明とキー</li>
<li><a href="notes.html">実装ノート</a>: 対応しているエスケープシーケンスと、端末としての決めごと</li>
</ul>
<p>Windows の実行ファイルには署名がないので、初めて起動するときに警告が出ることがある。</p>
</main>
</html>
HTML
} > "$out/index.html"
rm -r "$work"
ls -l "$out"
