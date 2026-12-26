#!/bin/bash
set -euo pipefail

# Synthetic core-only checks: no real Shadowrocket, no real shortcut, no
# network, no permission prompt. Expected count: 194.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$ROOT/.cache/clang}"
export TMPDIR="${TMPDIR:-$ROOT/.cache/tmp}"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$TMPDIR" "$ROOT/.cache/swiftpm"
exec swift run \
  --disable-sandbox \
  --scratch-path "$ROOT/.build" \
  --cache-path "$ROOT/.cache/swiftpm" \
  -Xswiftc -module-cache-path -Xswiftc "$CLANG_MODULE_CACHE_PATH" \
  ModeLinkOfflineChecks
