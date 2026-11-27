#!/bin/sh
# Build build/Halcyon.saver (release, ad-hoc signed). Double-click it to install.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product HalcyonSaver
SAVER=build/Halcyon.saver
rm -rf "$SAVER"
mkdir -p "$SAVER/Contents/MacOS" "$SAVER/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/libHalcyonSaver.dylib" "$SAVER/Contents/MacOS/Halcyon"
cp Resources/Saver-Info.plist "$SAVER/Contents/Info.plist"
mkdir -p "$SAVER/Contents/Resources/Wallpapers"
for p in Wallpapers/*.halcyon; do
  grep -q '"type": *"web"' "$p/manifest.json" || cp -R "$p" "$SAVER/Contents/Resources/Wallpapers/"
done
codesign --force --deep --sign - "$SAVER"
codesign --verify --deep --strict "$SAVER"
echo "Built $SAVER"
