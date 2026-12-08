#!/bin/sh
# Builds SteamStage.app next to this script. Needs Xcode command line tools (swiftc).
set -e
cd "$(dirname "$0")"
APP="build/SteamStage.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Icon compiled from icon/AppIcon.icon with: xcrun actool AppIcon.icon --compile out --platform macosx
#   --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist out/partial.plist
# The icon is optional: without icon/out/ the app simply gets the default icon.
if [ -f icon/out/AppIcon.icns ] && [ -f icon/out/Assets.car ]; then
    cp icon/out/AppIcon.icns icon/out/Assets.car "$APP/Contents/Resources/"
fi
swiftc -O -swift-version 5 main.swift ArtCard.swift -o "$APP/Contents/MacOS/SteamStage"
cp Info.plist "$APP/Contents/Info.plist"
# Sign with a local Apple Development identity if there is one: its signature stays the same
# across rebuilds, so the Accessibility approval isn't lost every time. Otherwise ad-hoc.
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}')
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi
codesign --verify --verbose=1 "$APP"
echo "built: $PWD/$APP"
