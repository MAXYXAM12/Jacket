#!/bin/zsh
set -e
ROOT="${0:A:h:h}"
DIST="$ROOT/dist"
APP="$DIST/Jacket.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")"
DMG="$DIST/Jacket-$VERSION-Demo.dmg"

swift build --disable-sandbox --package-path "$ROOT" -c release --arch arm64
BIN_DIR="$(swift build --disable-sandbox --package-path "$ROOT" -c release --arch arm64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Jacket" "$APP/Contents/MacOS/Jacket"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"
cp "$ROOT/NOTICE" "$APP/Contents/Resources/NOTICE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"

if command -v codesign >/dev/null; then
    codesign --force --sign - "$APP" >/dev/null
fi

rm -f "$DMG"
hdiutil create -quiet -volname "Jacket" -srcfolder "$APP" -ov -format UDZO "$DMG"
print "Built: $APP"
print "Disk image: $DMG"
