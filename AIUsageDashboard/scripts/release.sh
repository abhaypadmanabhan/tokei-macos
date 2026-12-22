#!/usr/bin/env bash
# Cut a distributable Tokei build: Developer ID build -> notarize -> staple
# -> DMG -> sign DMG -> notarize DMG -> staple -> Gatekeeper verify.
#
# Prereqs (one-time):
#   - "Developer ID Application" cert in login keychain
#   - xcrun notarytool store-credentials <profile> --apple-id ... --team-id ... --password ...
#   - brew install create-dmg
#
# Usage: scripts/release.sh   # version comes from project.yml MARKETING_VERSION
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${TOKEI_NOTARY_PROFILE:-voxi-notary}"
APP="$ROOT/dist/Tokei.app"

source "$ROOT/scripts/notarize.sh"

# 1. Build with Developer ID + secure timestamps
TOKEI_RELEASE=1 "$ROOT/scripts/build-app.sh"

# The appcast step needs Sparkle's EdDSA sign_update from the release tree's package
# artifacts. Check now, not after ~10 minutes of notarization. Twice in a row (0.10.0,
# 0.11.0) the cached artifact's bin/ had been emptied, leaving only old_dsa_scripts/, so
# a missing tool now clears the package cache and rebuilds once before giving up.
has_sign_update() {
  find "$ROOT/build/DerivedData-release/SourcePackages/artifacts" -path '*/bin/sign_update' \
    -not -path '*old_dsa_scripts*' -type f -perm -u+x 2>/dev/null | grep -q .
}
if ! has_sign_update; then
  echo "release: Sparkle sign_update missing; clearing the release package cache and rebuilding once." >&2
  rm -rf "${ROOT:?}/build/DerivedData-release/SourcePackages"
  TOKEI_RELEASE=1 "$ROOT/scripts/build-app.sh"
fi
if ! has_sign_update; then
  echo "release: Sparkle sign_update still missing after a fresh package resolve." >&2
  exit 1
fi

VERSION="$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)"
BUILD="$(defaults read "$APP/Contents/Info" CFBundleVersion)"
echo "Releasing Tokei $VERSION ($BUILD)"

# 2. Notarize the app (zip upload), then staple the ticket onto the .app
ZIP="$ROOT/dist/Tokei-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP" app
xcrun stapler staple "$APP"
rm -f "$ZIP"

# 3. Package, sign, and notarize the DMG (an unsigned DMG fails spctl even
# with a stapled ticket on the app inside it)
"$ROOT/scripts/make-dmg.sh" "$VERSION"
DMG="$ROOT/dist/Tokei-$VERSION-arm64.dmg"
SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
notarize "$DMG" dmg
xcrun stapler staple "$DMG"

# 4. Verify exactly what a downloader's Gatekeeper will check
spctl -a -vv -t install "$APP"
spctl -a -vv -t open --context context:primary-signature "$DMG"

# 5. Generate the signed Sparkle appcast for this release
"$ROOT/scripts/gen-appcast.sh"

echo ""
echo "Release artifact: $DMG"
echo "Appcast: $ROOT/dist/appcast.xml"
echo "Next: upload $DMG to the GitHub release, copy dist/appcast.xml -> docs/appcast.xml, commit + push."
