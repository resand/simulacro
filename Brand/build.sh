#!/bin/sh
# Redraws Brand/AppIcon.icns and the PNG previews from the SVG sources. Usage: Brand/build.sh
# AppIcon.icon is the same drawing for Icon Composer, with its dark colors, and run.sh compiles it: change both.
# Only needed after editing icon.svg; the .icns is kept in the repository so a normal build does not need this.
set -e
cd "$(dirname "$0")"
WORK=$(mktemp -d)
swiftc -O render.swift -o "$WORK/render"
mkdir "$WORK/AppIcon.iconset"
for SIZE in 16 32 128 256 512; do
    "$WORK/render" icon.svg "$WORK/AppIcon.iconset/icon_${SIZE}x${SIZE}.png" "$SIZE"
    "$WORK/render" icon.svg "$WORK/AppIcon.iconset/icon_${SIZE}x${SIZE}@2x.png" "$((SIZE * 2))"
done
iconutil -c icns "$WORK/AppIcon.iconset" -o AppIcon.icns
"$WORK/render" icon.svg icon.png 1024
"$WORK/render" icon-dark.svg icon-dark.png 1024
rm -rf "$WORK"
