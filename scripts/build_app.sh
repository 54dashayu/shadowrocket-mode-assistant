#!/bin/bash
set -euo pipefail

# Build a local development .app from this source. Does not launch it, install
# it to /Applications, touch Dock, change permissions, or notarize anything.
#
# Choose your own BUNDLE_ID/SIGN_IDENTITY. If SIGN_IDENTITY is empty, this
# creates an ad-hoc signature only (useful locally; never a distribution
# identity). To use your own Developer ID:
#   SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
#   BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' ./scripts/build_app.sh
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRODUCT="ShadowrocketModeAssistant"
BUNDLE_ID="${BUNDLE_ID:-org.example.ShadowrocketModeAssistant}"
APP_NAME="${APP_NAME:-Shadowrocket 模式助手.app}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
APP="$OUT_DIR/$APP_NAME"

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$ROOT/.cache/clang}"
export TMPDIR="${TMPDIR:-$ROOT/.cache/tmp}"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$TMPDIR" "$ROOT/.cache/swiftpm"

swift build \
  --disable-sandbox \
  --scratch-path "$ROOT/.build" \
  --cache-path "$ROOT/.cache/swiftpm" \
  -c release \
  --product "$PRODUCT" \
  -Xswiftc -module-cache-path -Xswiftc "$CLANG_MODULE_CACHE_PATH"

BIN_DIR="$(swift build --disable-sandbox --scratch-path "$ROOT/.build" \
  --cache-path "$ROOT/.cache/swiftpm" -c release --show-bin-path)"
BIN="$BIN_DIR/$PRODUCT"
test -x "$BIN"

case "$APP" in
  "$OUT_DIR"/?.app|"$OUT_DIR"/*.app) ;;
  *) echo "Unexpected app path: $APP" >&2; exit 1 ;;
esac
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$PRODUCT"
cp "$ROOT/Resources/Info.plist.in" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/Icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"

if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp \
    --identifier "$BUNDLE_ID" "$APP"
else
  codesign --force --sign - --options runtime --timestamp=none \
    --identifier "$BUNDLE_ID" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP"
echo "Bundle ID: $BUNDLE_ID"
echo "No permission was requested; no app was launched."
