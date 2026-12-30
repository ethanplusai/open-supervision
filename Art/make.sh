#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
clang++ -std=c++17 -O3 -ffast-math -framework CoreGraphics -framework CoreFoundation -framework ImageIO Optics.cpp -o "$tmp/optics"
"$tmp/optics" 896 0 Lens.png
setdir="$tmp/Supervision.iconset"
mkdir "$setdir"
for n in 16 32 64 128 256 512 1024; do
    "$tmp/optics" "$n" 1 "$tmp/$n.png"
done
for n in 16 32 128 256 512; do
    cp "$tmp/$n.png" "$setdir/icon_${n}x${n}.png"
    cp "$tmp/$((n*2)).png" "$setdir/icon_${n}x${n}@2x.png"
done
iconutil -c icns -o Supervision.icns "$setdir"
