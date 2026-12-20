#!/bin/bash
# Builds Kestrel.app from the Swift package and signs it so macOS can remember its permissions.
# Usage: ./scripts/build_app.sh [debug|release]   (default release)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
APP="build/Kestrel.app"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Kestrel"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Kestrel"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# A stable signing identity keeps Accessibility/Screen Recording grants across rebuilds.
# With no Apple Development certificate, an ad-hoc signature is used (re-grant after each rebuild).
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')"
if [ -n "$IDENTITY" ]; then
  echo "==> signing with: $IDENTITY"
  codesign --force --deep --sign "$IDENTITY" "$APP"
else
  echo "==> no developer certificate found; ad-hoc signing"
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --verbose=1 "$APP"
echo "==> done: $(pwd)/$APP"
echo "    open it with:  open $APP"
