#!/bin/bash
# Builds Kestrel.app, packs it into build/Kestrel.dmg, and notarizes it when NOTARY_PROFILE is set.
# Usage: ./scripts/make_dmg.sh            (env NOTARY_PROFILE = a notarytool keychain profile name, optional)
set -euo pipefail
cd "$(dirname "$0")/.."
DMG="build/Kestrel.dmg"

echo "==> building the app"
bash ./scripts/build_app.sh release

echo "==> creating $DMG"
rm -f "$DMG"
hdiutil create -volname Kestrel -srcfolder build/Kestrel.app -ov -format UDZO "$DMG"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "==> notarizing (profile: $NOTARY_PROFILE)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
else
  echo "==> NOTARY_PROFILE not set; skipping notarization"
fi
echo "==> done: $(pwd)/$DMG"
