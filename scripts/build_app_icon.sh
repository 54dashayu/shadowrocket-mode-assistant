#!/bin/bash
set -euo pipefail

# Rebuild the standard macOS iconset/.icns from the retained original PNG.
# Uses only Apple's sips and iconutil; the original source is never modified.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/Resources/Icon/AppIcon-1254.png"
ICONSET="$ROOT/Resources/Icon/AppIcon.iconset"
OUTPUT="$ROOT/Resources/Icon/AppIcon.icns"

test -f "$SOURCE"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

make_icon() {
  local name="$1"
  local size="$2"
  /usr/bin/sips -z "$size" "$size" "$SOURCE" --out "$ICONSET/$name" >/dev/null
}

# The ten entries required for a standard macOS .icns (with @2x Retina pairs).
make_icon icon_16x16.png 16
make_icon icon_16x16@2x.png 32
make_icon icon_32x32.png 32
make_icon icon_32x32@2x.png 64
make_icon icon_128x128.png 128
make_icon icon_128x128@2x.png 256
make_icon icon_256x256.png 256
make_icon icon_256x256@2x.png 512
make_icon icon_512x512.png 512
make_icon icon_512x512@2x.png 1024

/usr/bin/iconutil -c icns "$ICONSET" -o "$OUTPUT"
echo "Built $OUTPUT from $SOURCE"
