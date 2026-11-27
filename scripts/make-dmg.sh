#!/bin/sh
# Build build/Halcyon-<version>.dmg with the app, the screen saver and install notes.
# Ad-hoc signed (no Developer ID): first launch needs "Open Anyway" (see the notes inside).
set -eu
cd "$(dirname "$0")/.."
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
scripts/make-app.sh >/dev/null
scripts/make-saver.sh >/dev/null
STAGE=build/dmg
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R build/Halcyon.app build/Halcyon.saver "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read Me First.txt" <<TXT
Halcyon $VERSION: live wallpapers for macOS

INSTALL
1. Drag Halcyon.app onto Applications.
2. Optional: double-click Halcyon.saver to add the screen saver.

FIRST LAUNCH (Halcyon is free and open source but not notarized by Apple)
macOS will say it "cannot verify" Halcyon. To open it:
  • macOS 15 and newer: try to open it once, then System Settings › Privacy & Security,
    scroll down and click "Open Anyway" next to Halcyon.
  • macOS 14: right-click (Control-click) Halcyon.app › Open › Open.
  • Or in Terminal:  xattr -dr com.apple.quarantine /Applications/Halcyon.app
You only need to do this once.

NO WARNINGS AT ALL: build it on your Mac instead (needs Xcode Command Line Tools):
  curl -fsSL https://raw.githubusercontent.com/Laith-o1/halcyon/main/scripts/install.sh | sh

Source, issues and updates: https://github.com/Laith-o1/halcyon
TXT
OUT="build/Halcyon-$VERSION.dmg"
rm -f "$OUT"
hdiutil create -quiet -volname "Halcyon $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT"
shasum -a 256 "$OUT" | tee "$OUT.sha256"
echo "Built $OUT"
