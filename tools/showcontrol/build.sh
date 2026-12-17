#!/bin/sh
# Builds "Show Control.app" in tools/showcontrol/build (needs Xcode's command line tools).
# The display preview inside it is the firmware's own scene code (src/render), compiled for the Mac.
# Exo 2 and Sora are copied in from ~/Library/Fonts; Matter lights run from matter/ (npm install there first).
set -e
cd "$(dirname "$0")"
ROOT=../..
APP="build/Show Control.app"
OBJ=build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts" "$OBJ"
for src in demo.cpp "$ROOT"/src/render/*.cpp; do
    xcrun clang++ -std=c++17 -O2 -I. -I"$ROOT/include" -I"$ROOT/src" -c "$src" -o "$OBJ/$(basename "$src" .cpp).o"
done
xcrun swiftc -O -swift-version 5 -import-objc-header DemoBridge.h Audio.swift Drums.swift DrumModel.swift Display.swift Lamps.swift Fixtures.swift Rig.swift Show.swift Web.swift Relay.swift Screen.swift Tiles.swift Launchkey.swift Panel.swift Desk.swift DMX.swift OSC.swift Now.swift Hits.swift Projector.swift TilesDesk.swift Autopilot.swift Pris.swift PrisFeed.swift Style.swift Views.swift Live.swift main.swift \
    "$OBJ"/*.o -lc++ -o "$APP/Contents/MacOS/Show Control"
cp Info.plist "$APP/Contents/Info.plist"
# The Matter helper runs from Application Support: macOS holds back anything the app starts from
# reading the Documents folder.
HELPER="$HOME/Library/Application Support/Show Control/matter"
mkdir -p "$HELPER"
rsync -a --delete --exclude .matter matter/ "$HELPER/"
/usr/libexec/PlistBuddy -c "Add :MatterHelper string $HELPER" "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/web"
cp web/index.html "$APP/Contents/Resources/web/"
mkdir -p "$APP/Contents/Resources/pris"
cp pris/led-head.png "$APP/Contents/Resources/pris/"
mkdir -p "$APP/Contents/Resources/screen"
cp screen/index.html screen/three.min.js "$APP/Contents/Resources/screen/"
sips -z 180 180 AppIcon.png --out "$APP/Contents/Resources/web/icon.png" >/dev/null
for f in Exo2.0-SemiBold.otf Sora-Regular.ttf Sora-Light.ttf; do
    if [ -f "$HOME/Library/Fonts/$f" ]; then cp "$HOME/Library/Fonts/$f" "$APP/Contents/Resources/Fonts/"; else echo "Missing font $f"; fi
done
# Signed with a local certificate when there is one ("Show Control Local Signing" in the login
# keychain), so a rebuild keeps the app's identity and macOS keeps its recording permission;
# otherwise ad hoc (each build then asks again).
if security find-identity -p codesigning 2>/dev/null | grep -q "Show Control Local Signing"; then
    codesign --force --sign "Show Control Local Signing" "$APP"
else
    codesign --force --sign - "$APP" 2>/dev/null
fi
echo "Built tools/showcontrol/$APP"
