#!/bin/sh
# Renders assets/Drakkar.icns from assets/logo.svg. Run after the logo changes
# and commit the result: packaging copies the .icns, so CI and other machines
# need no SVG renderer. Needs rsvg-convert (brew install librsvg).
set -eu
cd "$(dirname "$0")/.."

if ! command -v rsvg-convert >/dev/null 2>&1; then
  echo "render_icon: rsvg-convert not found (brew install librsvg)" >&2
  exit 1
fi

ICONSET=build/Drakkar.iconset
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  rsvg-convert -w "$size" -h "$size" assets/logo.svg -o "$ICONSET/icon_${size}x${size}.png"
  rsvg-convert -w $((size * 2)) -h $((size * 2)) assets/logo.svg -o "$ICONSET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$ICONSET" -o assets/Drakkar.icns
rm -rf "$ICONSET"
echo "Rendered assets/Drakkar.icns"
