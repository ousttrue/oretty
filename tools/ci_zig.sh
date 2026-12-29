#!/bin/sh
# GitHub Actions で Zig を入れる。配布物のハッシュを照合してから展開する。
# 値は https://ziglang.org/download/index.json にある。版を上げたら一緒に替える。
set -eu
version=0.17.1
case "$RUNNER_OS" in
Windows)
    name=zig-x86_64-windows-$version
    file=$name.zip
    sum=b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e
    ;;
*)
    name=zig-x86_64-linux-$version
    file=$name.tar.xz
    sum=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
    ;;
esac
cd "$RUNNER_TEMP"
curl -fsSL --retry 3 -o "$file" "https://ziglang.org/download/$version/$file"
echo "$sum *$file" | sha256sum -c -
case "$file" in
*.zip) "$SYSTEMROOT/System32/tar.exe" -xf "$file" ;; # Git Bash に unzip があるとは限らない
*) tar -xf "$file" ;;
esac
echo "$RUNNER_TEMP/$name" >> "$GITHUB_PATH"
