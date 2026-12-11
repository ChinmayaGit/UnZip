#!/bin/bash
# Builds UnZip.app (release) into ./build. Usage: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/UnZip.app
rm -rf "$APP"
mkdir -p build && touch build/.metadata_never_index   # keep build copies out of Spotlight/Launchpad
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/UnZip "$APP/Contents/MacOS/UnZip"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# UnRAR helper (RARLAB's official source in ThirdParty/unrar) for RAR / RAR 7 archives.
UNRAR_SRC=ThirdParty/unrar
if [[ ! -x "$UNRAR_SRC/unrar" || "$UNRAR_SRC/makefile" -nt "$UNRAR_SRC/unrar" ]]; then
  echo "Building UnRAR…"
  make -C "$UNRAR_SRC" -j"$(sysctl -n hw.ncpu)" \
    CXXFLAGS="-O2 -std=c++11 -Wno-logical-op-parentheses -Wno-switch -Wno-dangling-else -march=armv8-a+crypto -mmacosx-version-min=13.0" \
    LDFLAGS="-pthread -mmacosx-version-min=13.0" unrar >/dev/null
fi
mkdir -p "$APP/Contents/Helpers"
cp "$UNRAR_SRC/unrar" "$APP/Contents/Helpers/unrar"
cp "$UNRAR_SRC/license.txt" "$APP/Contents/Resources/UnRAR-License.txt"

# App icon
ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
swift scripts/make-icon.swift build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Sign with the first code-signing identity in the keychain (override with SIGN_IDENTITY=...),
# falling back to ad-hoc signing when none exists.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/"/{print $2; exit}')}"
if [[ -n "$IDENTITY" ]]; then
  echo "Signing with: $IDENTITY"
  codesign --force --timestamp=none --options runtime --sign "$IDENTITY" "$APP/Contents/Helpers/unrar"
  codesign --force --timestamp=none --options runtime --sign "$IDENTITY" "$APP"
else
  echo "No signing identity found; using ad-hoc signature"
  codesign --force --sign - "$APP/Contents/Helpers/unrar"
  codesign --force --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
xattr -cr "$APP"
echo "Built $APP"
if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/UnZip.app
  ditto "$APP" /Applications/UnZip.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/UnZip.app
  echo "Installed to /Applications/UnZip.app"
fi
