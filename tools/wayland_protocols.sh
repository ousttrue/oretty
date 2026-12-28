#!/bin/sh
# third_party/glfw/deps/wayland の XML から、GLFW が読むヘッダーを src/ui/wayland/ に作る。
# GLFW の版を上げたときだけ、Linux で、リポジトリの一番上から動かす。wayland-scanner が要る。
set -eu
out=src/ui/wayland
mkdir -p "$out"
for xml in third_party/glfw/deps/wayland/*.xml; do
    name=$(basename "$xml" .xml)
    wayland-scanner client-header "$xml" "$out/$name-client-protocol.h"
    wayland-scanner private-code "$xml" "$out/$name-client-protocol-code.h"
done
