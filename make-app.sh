#!/bin/bash
#
# make-app.sh — build Plate Splitter and assemble a real .app bundle.
#
# Produces, in ./dist:
#   Plate Splitter.app     a double-clickable macOS application
#   PlateSplitter.zip      the app, zipped for handing to someone else
#   PlateSplitter.dmg      optional disk image (--dmg)
#
# Usage
#   ./make-app.sh                 build and bundle
#   ./make-app.sh --run           build, bundle, launch
#   ./make-app.sh --install       build, bundle, copy into /Applications
#   ./make-app.sh --dmg           also write a disk image
#   ./make-app.sh --no-sign       skip codesigning
#
# Environment
#   BUNDLE_ID       default com.platesplitter.app
#   VERSION         default 1.0.0
#   BUILD_NUMBER    default 1
#   MIN_MACOS       default 13.0
#   SIGN_IDENTITY   default "-" (ad-hoc). Set a "Developer ID Application: …"
#                   identity to sign for distribution on other Macs.
#
# Signing notes
#   "-" signs ad hoc, which is enough to launch the app on the machine that
#   built it. For other people's Macs Gatekeeper needs a Developer ID
#   signature plus notarization:
#       xcrun notarytool submit dist/PlateSplitter.zip \
#           --keychain-profile "AC_PASSWORD" --wait
#       xcrun stapler staple "dist/Plate Splitter.app"
#

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

APP_NAME="Plate Splitter"
EXECUTABLE="PlateSplitter"
BUNDLE_ID="${BUNDLE_ID:-com.platesplitter.app}"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
MIN_MACOS="${MIN_MACOS:-13.0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

OUT="$ROOT/dist"
APP="$OUT/$APP_NAME.app"

RUN_AFTER=0
INSTALL_AFTER=0
MAKE_DMG=0
DO_SIGN=1

for arg in "$@"; do
  case "$arg" in
    --run) RUN_AFTER=1 ;;
    --install) INSTALL_AFTER=1 ;;
    --dmg) MAKE_DMG=1 ;;
    --no-sign) DO_SIGN=0 ;;
    -h|--help) sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg"; exit 2 ;;
  esac
done

if [[ ! -f "$ROOT/Package.swift" ]]; then
  echo "error: no Package.swift in $ROOT — run this from the package directory." >&2
  exit 2
fi

if [[ ! -d "$ROOT/Sources/PlateSplitter" ]]; then
  echo "error: Sources/PlateSplitter is missing." >&2
  exit 2
fi

echo "==> Building release binary"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY="$BIN_DIR/$EXECUTABLE"

if [[ ! -x "$BINARY" ]]; then
  echo "error: expected executable not found: $BINARY" >&2
  exit 1
fi

echo "==> Assembling $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BINARY" "$APP/Contents/MacOS/$EXECUTABLE"
strip -x "$APP/Contents/MacOS/$EXECUTABLE" 2>/dev/null || true

# ------------------------------------------------------------------ Info.plist
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$EXECUTABLE</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleSignature</key>
    <string>????</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.graphics-design</string>
    <key>NSHumanReadableCopyright</key>
    <string>Plate Splitter</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

# ---------------------------------------------------------------------- icon
# Drop an AppIcon.iconset/ folder in Resources/ and it is compiled here;
# an AppIcon.icns is copied as-is.
if [[ -d "$ROOT/Resources/AppIcon.iconset" ]]; then
  echo "==> Building icon from Resources/AppIcon.iconset"
  iconutil -c icns "$ROOT/Resources/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP/Contents/Info.plist"
elif [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  echo "==> Copying Resources/AppIcon.icns"
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP/Contents/Info.plist"
else
  echo "==> No icon supplied (optional: Resources/AppIcon.iconset)"
fi

# ------------------------------------------------------------------- signing
if [[ "$DO_SIGN" == "1" ]]; then
  echo "==> Codesigning with identity: $SIGN_IDENTITY"

  # iCloud Drive re-attaches Finder tags to anything under ~/Documents, and
  # codesign refuses a bundle carrying com.apple.FinderInfo. Strip, sign, and
  # retry if the sync agent won the race between the two.
  signed=0
  for attempt in 1 2 3 4 5; do
    xattr -cr "$APP" 2>/dev/null || true
    find "$APP" -name '._*' -delete 2>/dev/null || true
    find "$APP" -name '.DS_Store' -delete 2>/dev/null || true

    if [[ "$SIGN_IDENTITY" == "-" ]]; then
      if codesign --force --sign - --timestamp=none "$APP" 2>/dev/null; then
        signed=1
        break
      fi
    else
      if codesign --force --options runtime --timestamp \
                  --sign "$SIGN_IDENTITY" "$APP" 2>/dev/null; then
        signed=1
        break
      fi
    fi

    echo "    codesign attempt $attempt failed (detritus re-attached); retrying"
    sleep 1
  done

  if [[ "$signed" != "1" ]]; then
    echo "error: codesign failed after 5 attempts." >&2
    echo "       iCloud Drive keeps re-tagging the bundle. Move the project" >&2
    echo "       outside ~/Documents, or run:" >&2
    echo "         xattr -cr \"$APP\" && codesign --force --sign - \"$APP\"" >&2
    exit 1
  fi

  codesign --verify --strict --verbose=2 "$APP"
else
  echo "==> Skipping codesigning"
fi

# ------------------------------------------------------------------ archives
echo "==> Writing dist/PlateSplitter.zip"
rm -f "$OUT/PlateSplitter.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/PlateSplitter.zip"

if [[ "$MAKE_DMG" == "1" ]]; then
  echo "==> Writing dist/PlateSplitter.dmg"
  rm -f "$OUT/PlateSplitter.dmg"
  hdiutil create -volname "$APP_NAME" -srcfolder "$APP" -ov -format UDZO \
          "$OUT/PlateSplitter.dmg" >/dev/null
fi

# ---------------------------------------------------------------- install/run
if [[ "$INSTALL_AFTER" == "1" ]]; then
  echo "==> Installing to /Applications"
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  echo "    installed: /Applications/$APP_NAME.app"
fi

echo
echo "Built:"
echo "  $APP"
[[ -f "$OUT/PlateSplitter.zip" ]] && echo "  $OUT/PlateSplitter.zip"
[[ -f "$OUT/PlateSplitter.dmg" ]] && echo "  $OUT/PlateSplitter.dmg"
echo
echo "Open it with:  open \"$APP\""

if [[ "$RUN_AFTER" == "1" ]]; then
  echo "==> Launching"
  open "$APP"
fi
