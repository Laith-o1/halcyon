#!/bin/sh
# Build build/Halcyon.app (release, ad-hoc signed). Usage: scripts/make-app.sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Halcyon
APP=build/Halcyon.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Halcyon" "$APP/Contents/MacOS/Halcyon"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Wallpapers "$APP/Contents/Resources/Wallpapers"
swift scripts/make-icon.swift "$APP/Contents/Resources/AppIcon.icns" >/dev/null 2>&1 || echo "warning: icon generation failed"
codesign --force --deep --sign - --options runtime "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
