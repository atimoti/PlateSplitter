#!/bin/bash
#
# make-dmg.sh — build a drag-to-Applications installer disk image for
# Plate Splitter.
#
# What it produces (in ./dist):
#   PlateSplitter-<version>.dmg
#     Plate Splitter.app
#     Applications -> /Applications   (drag the app onto it)
#
# Usage
#   ./make-dmg.sh                package the app already in dist/, write the dmg
#   ./make-dmg.sh --build        run ./make-app.sh first, then package
#   ./make-dmg.sh --notarize     also submit to Apple and staple the ticket
#
# Environment
#   VERSION         default 1.0.0 — appears in the dmg file name and volume name
#   SIGN_IDENTITY   default "-" (ad-hoc). A "Developer ID Application: …" is
#                   needed for the dmg to open cleanly on other Macs.
#   NOTARY_PROFILE  keychain profile created with:
#                     xcrun notarytool store-credentials "AC_PASSWORD" \
#                       --apple-id you@example.com --team-id TEAMID \
#                       --password <app-specific-password>
#
# Order of operations
#   1. staging folder in /tmp — outside iCloud, so no Finder tags or
#      AppleDouble files end up inside the image
#   2. app copied with ditto --norsrc --noextattr --noqtn
#   3. /Applications symlink beside it
#   4. hdiutil image, compressed (UDZO)
#   5. the dmg itself signed when a real identity is given
#   6. optional notarize + staple
#

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

APP_NAME="Plate Splitter"
VERSION="${VERSION:-1.0.0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AC_PASSWORD}"

APP="$ROOT/dist/$APP_NAME.app"
OUT="$ROOT/dist"
DMG="$OUT/PlateSplitter-$VERSION.dmg"

DO_BUILD=0
DO_NOTARIZE=0

for arg in "$@"; do
  case "$arg" in
    --build) DO_BUILD=1 ;;
    --notarize) DO_NOTARIZE=1 ;;
    -h|--help) sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg"; exit 2 ;;
  esac
done

# ---------------------------------------------------------------- build the app

if [[ "$DO_BUILD" == "1" || ! -d "$APP" ]]; then
  echo "==> Building the app first"
  "$ROOT/make-app.sh"
fi

if [[ ! -d "$APP" ]]; then
  echo "error: $APP not found. Run ./make-app.sh first." >&2
  exit 1
fi

# ------------------------------------------------------------------ staging

echo "==> Staging in /tmp (outside iCloud, so no Finder tags land in the image)"
STAGE="$(mktemp -d /tmp/platesplitter-dmg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/$APP_NAME.app"

# Drag-to-install convenience: the Applications folder is reachable from the
# mounted image.
ln -s /Applications "$STAGE/Applications"

# Belt and braces against anything the sync agent attached to the original.
xattr -cr "$STAGE/$APP_NAME.app" 2>/dev/null || true
find "$STAGE/$APP_NAME.app" \( -name '._*' -o -name '.DS_Store' \) -delete 2>/dev/null || true

# ---------------------------------------------------------------------- dmg

echo "==> Writing $DMG"
rm -f "$DMG"
hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$STAGE" \
  -ov -format UDZO \
  "$DMG" >/dev/null

# -------------------------------------------------------------------- signing

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "==> dmg left unsigned (ad-hoc app)."
  echo "    Recipients will need to right-click ▸ Open, or"
  echo "      xattr -dr com.apple.quarantine \"/Applications/$APP_NAME.app\""
else
  echo "==> Signing the dmg with: $SIGN_IDENTITY"
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  codesign --verify --verbose=2 "$DMG"
fi

# ----------------------------------------------------------------- notarizing

if [[ "$DO_NOTARIZE" == "1" ]]; then
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "error: notarization needs a Developer ID signature, not ad-hoc." >&2
    exit 1
  fi

  echo "==> Submitting to Apple for notarization (this takes a few minutes)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

  echo "==> Stapling the ticket to the dmg"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
fi

# ------------------------------------------------------------------ report

echo
echo "Built:"
echo "  $DMG"
echo
echo "Size: $(du -h "$DMG" | cut -f1)"
echo "Open it with:  open \"$DMG\""

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo
  echo "This image carries an ad-hoc signed app, which Gatekeeper blocks on other"
  echo "Macs. To ship it: SIGN_IDENTITY=\"Developer ID Application: …\" \\"
  echo "  ./make-dmg.sh --notarize"
fi
