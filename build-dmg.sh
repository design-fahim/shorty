#!/bin/bash
# Builds Shorty.app (universal: Apple Silicon + Intel) and Shorty.dmg.
# Run on a Mac with Xcode Command Line Tools:  ./build-dmg.sh
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Xcode Command Line Tools লাগবে — install window খুলছি।"
  echo "Install শেষ হলে আবার ./build-dmg.sh চালাও।"
  xcode-select --install
  exit 1
fi

APP="build/Shorty.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Compiling (arm64 + x86_64)…"
for ARCH in arm64 x86_64; do
  swiftc -O -whole-module-optimization \
    -target "${ARCH}-apple-macos14.0" \
    -framework AppKit -framework ScreenCaptureKit \
    -framework Network -framework CryptoKit -framework Carbon \
    Sources/*.swift -o "build/Shorty-${ARCH}"
done
lipo -create build/Shorty-arm64 build/Shorty-x86_64 -output "$APP/Contents/MacOS/Shorty"
chmod +x "$APP/Contents/MacOS/Shorty"

cp Info.plist "$APP/Contents/Info.plist"

echo "→ App icon…"
ICONSET="build/AppIcon.iconset"
mkdir -p "$ICONSET"
for SIZE in 16 32 128 256 512; do
  sips -z $SIZE $SIZE Assets/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}.png" >/dev/null
  DOUBLE=$((SIZE * 2))
  sips -z $DOUBLE $DOUBLE Assets/AppIcon.png --out "$ICONSET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "→ Signing (ad-hoc)…"
# Ad-hoc signing is enough to run on your own Mac. For public distribution
# without Gatekeeper warnings you need a Developer ID certificate +
# notarization — see README.
codesign --force --deep --sign - "$APP"

echo "→ DMG…"
STAGE="build/dmg-stage"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Shorty" -srcfolder "$STAGE" -ov -format UDZO "Shorty.dmg" >/dev/null

echo "✓ Done: $(pwd)/Shorty.dmg"
open -R Shorty.dmg
