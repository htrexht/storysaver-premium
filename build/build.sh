#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

OUT="libstorypremium.dylib"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

clang -arch arm64 -dynamiclib -O2 \
  -fobjc-arc \
  -isysroot "$SDK" \
  -miphoneos-version-min=13.0 \
  -framework Foundation \
  -framework UIKit \
  -Wl,-install_name,@executable_path/libstorypremium.dylib \
  -o "$OUT" story_premium.m

file "$OUT"
command -v ldid >/dev/null || { echo "ldid missing" >&2; exit 1; }
ldid -S "$OUT"
echo "built $OUT ($(stat -f%z "$OUT") bytes)"
shasum -a 256 "$OUT"
