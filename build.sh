#!/bin/bash
# Builds "SZ Cable Test.app" into build/. With --release: Developer ID signature, notarization, staple, disk image.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/SZ Cable Test.app"
IDENTITY="Developer ID Application: INTUITION Robotique & Technologies (66LJ4BV7Q3)"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
xcrun swiftc -O -target arm64-apple-macos14 -o "$APP/Contents/MacOS/sz-cable-test" Sources/*.swift
xcrun clang -O2 -target arm64-apple-macos14 -o "$APP/Contents/Helpers/cable-helper" helper.c
cp Info.plist "$APP/Contents/Info.plist"
ICONSET=build/AppIcon.iconset; mkdir -p "$ICONSET"
xcrun swiftc -o build/make-icon make-icon.swift
for n in 16 32 128 256 512; do
  build/make-icon "$ICONSET/icon_${n}x${n}.png" $n
  build/make-icon "$ICONSET/icon_${n}x${n}@2x.png" $((n * 2))
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
if [[ "${1:-}" == "--release" ]]; then
  codesign --force --options runtime --timestamp --identifier com.intuition.szcabletest.helper --sign "$IDENTITY" "$APP/Contents/Helpers/cable-helper"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
  ditto -c -k --keepParent "$APP" build/SZCableTest.zip
  xcrun notarytool submit build/SZCableTest.zip --keychain-profile shenzhenpdf-notary --wait
  xcrun stapler staple "$APP"
  spctl -a -vv "$APP"
  # The installer disk image, signed and notarized as well.
  # dmgbuild writes the window layout without Finder; electron-builder's bundled copy (Shenzhen 3D's builds fetch it).
  DMGPYTHON="${DMGPYTHON:-$HOME/Library/Caches/electron-builder/dmg-builder@1.2.5/dmgbuild-bundle-arm64-75c8a6c-9epj3/python/bin/python3}"
  tiffutil -cathidpicheck dmg/dmg-background.png dmg/dmg-background@2x.png -out build/dmg-background.tiff >/dev/null
  "$DMGPYTHON" -I -m dmgbuild -s dmg/settings.py -D app="$APP" -D background=build/dmg-background.tiff "SZ Cable Test" build/SZCableTest.dmg
  codesign --force --timestamp --sign "$IDENTITY" build/SZCableTest.dmg
  xcrun notarytool submit build/SZCableTest.dmg --keychain-profile shenzhenpdf-notary --wait
  xcrun stapler staple build/SZCableTest.dmg
  spctl -a -vv -t open --context context:primary-signature build/SZCableTest.dmg
else
  codesign --force --sign - "$APP/Contents/Helpers/cable-helper"
  codesign --force --sign - "$APP"
fi
