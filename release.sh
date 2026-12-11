#!/bin/bash
# Builds a distributable UnZip release: universal (Apple Silicon + Intel) app, signed, packed as DMG + ZIP.
#
#   ./release.sh                      # version from Resources/Info.plist
#   VERSION=1.1.0 ./release.sh
#
# Signing / notarization (optional, needed so other Macs open it without a warning):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"   default: first "Developer ID Application" in keychain
#   NOTARY_PROFILE=unzip-notary       a profile saved with:
#       xcrun notarytool store-credentials unzip-notary --apple-id you@example.com --team-id TEAMID --password <app-specific-password>
# Without a Developer ID the app is ad-hoc signed; users then open it once via right-click ▸ Open
# (or System Settings ▸ Privacy & Security ▸ Open Anyway).
set -euo pipefail
cd "$(dirname "$0")"

PLIST=Resources/Info.plist
VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
OUT=dist
WORK=build/release
APP="$WORK/UnZip.app"
MIN_OS=13.0

echo "==> UnZip $VERSION ($BUILD_NUMBER)"
rm -rf "$WORK" && mkdir -p "$WORK" "$OUT"
touch build/.metadata_never_index   # keep build copies out of Spotlight/Launchpad

# 1. Universal app binary
echo "==> Building universal app"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/UnZip"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN" "$APP/Contents/MacOS/UnZip"
cp "$PLIST" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"

# 2. Universal UnRAR helper
echo "==> Building universal UnRAR"
for ARCH in arm64 x86_64; do
  SRC="$WORK/unrar-$ARCH"
  rm -rf "$SRC" && cp -R ThirdParty/unrar "$SRC"
  rm -f "$SRC"/*.o "$SRC/unrar"
  EXTRA=""; [[ $ARCH == arm64 ]] && EXTRA="-march=armv8-a+crypto"
  make -C "$SRC" -j"$(sysctl -n hw.ncpu)" CXX="c++ -arch $ARCH" \
    CXXFLAGS="-O2 -std=c++11 -Wno-logical-op-parentheses -Wno-switch -Wno-dangling-else $EXTRA -mmacosx-version-min=$MIN_OS" \
    LDFLAGS="-pthread -arch $ARCH -mmacosx-version-min=$MIN_OS" unrar >/dev/null 2>&1
done
lipo -create "$WORK/unrar-arm64/unrar" "$WORK/unrar-x86_64/unrar" -output "$APP/Contents/Helpers/unrar"
cp ThirdParty/unrar/license.txt "$APP/Contents/Resources/UnRAR-License.txt"

# 3. Icon
echo "==> Rendering icon"
ICONSET="$WORK/AppIcon.iconset"; mkdir -p "$ICONSET"
swift scripts/make-icon.swift "$WORK/icon-1024.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$WORK/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# 4. Sign
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')}"
xattr -cr "$APP"
if [[ -n "$IDENTITY" ]]; then
  echo "==> Signing with: $IDENTITY"
  SIGN=(codesign --force --options runtime --timestamp --sign "$IDENTITY")
else
  echo "==> No Developer ID found: ad-hoc signing (users must right-click ▸ Open the first time)"
  SIGN=(codesign --force --options runtime --sign -)
fi
"${SIGN[@]}" "$APP/Contents/Helpers/unrar"
"${SIGN[@]}" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"

# 5. Smoke test the packaged binaries
echo "==> Self-test"
UNZIP_UNRAR="$APP/Contents/Helpers/unrar" "$APP/Contents/MacOS/UnZip" --selftest | tail -1
# The Intel slice is only checked statically: launching it under Rosetta makes macOS 27+
# flag the app with an "App Update Required" (Rosetta deprecation) warning.
for f in "$APP/Contents/MacOS/UnZip" "$APP/Contents/Helpers/unrar"; do
  for a in arm64 x86_64; do lipo "$f" -verify_arch "$a" || { echo "ERROR: $f lacks $a"; exit 1; }; done
done
echo "   universal: arm64 + x86_64"

# 6. DMG with drag-to-Applications layout + ZIP
echo "==> Packaging"
STAGE="$WORK/dmg"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read Me First.txt" <<EOF
UnZip $VERSION — archive manager for macOS (Apple Silicon and Intel, macOS $MIN_OS or later)

Install: drag UnZip into the Applications folder.

If macOS says UnZip "cannot be opened" or offers "Move to Trash":
  1. Click Done (do not move it to the Trash).
  2. Open System Settings ▸ Privacy & Security, scroll down and click "Open Anyway" next to UnZip.
     (On older macOS: right-click UnZip in Applications ▸ Open ▸ Open.)
  Or in Terminal:  xattr -dr com.apple.quarantine /Applications/UnZip.app

RAR support uses UnRAR by Alexander Roshal (freeware); see UnZip.app/Contents/Resources/UnRAR-License.txt.
EOF
DMG="$OUT/UnZip-$VERSION.dmg"
ZIP="$OUT/UnZip-$VERSION.zip"
rm -f "$DMG" "$ZIP"
hdiutil create -volname "UnZip $VERSION" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG" >/dev/null
[[ -n "$IDENTITY" ]] && codesign --force --timestamp --sign "$IDENTITY" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"
rm -rf "$STAGE"   # the DMG holds the copy; avoid a duplicate app on disk

# 7. Notarize (only possible with a Developer ID + saved notary profile)
if [[ -n "$IDENTITY" && -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> Notarizing (this can take a few minutes)"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler staple "$APP" || true
  rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
  spctl -a -t open --context context:primary-signature -vv "$DMG" || true
else
  echo "==> Skipping notarization (needs a Developer ID Application certificate and NOTARY_PROFILE)"
fi

(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > "UnZip-$VERSION.sha256")
echo
echo "Release files:"
ls -lh "$DMG" "$ZIP" "$OUT/UnZip-$VERSION.sha256"
