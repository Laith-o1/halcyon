#!/bin/sh
# Halcyon installer: builds from source on this Mac, so macOS never quarantines the app
# (no Developer ID / notarization needed). Needs Xcode or the Command Line Tools (swift).
#
#   curl -fsSL https://raw.githubusercontent.com/Laith-o1/halcyon/main/scripts/install.sh | sh
#   or, from a clone:  scripts/install.sh [--with-saver] [--no-launch]
set -eu

REPO="https://github.com/Laith-o1/halcyon.git"
SRC="${HALCYON_SRC:-$HOME/Library/Application Support/Halcyon/src}"
APPS="${HALCYON_APPS_DIR:-$HOME/Applications}"
WITH_SAVER=0; LAUNCH=1
for a in "$@"; do
  case "$a" in
    --with-saver) WITH_SAVER=1 ;;
    --no-launch) LAUNCH=0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }

[ "$(uname -s)" = "Darwin" ] || { echo "Halcyon is macOS only." >&2; exit 1; }
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || { echo "Halcyon needs macOS 14 or newer." >&2; exit 1; }
if ! command -v swift >/dev/null 2>&1; then
  say "Swift not found. Installing the Command Line Tools (a system dialog will appear)…"
  xcode-select --install || true
  echo "Re-run this installer when the Command Line Tools finish installing."; exit 1
fi

# Use the clone we're in, otherwise clone/update a private copy.
HERE="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd || true)"
if [ -n "$HERE" ] && [ -f "$HERE/Package.swift" ] && grep -q '"Halcyon"' "$HERE/Package.swift"; then
  SRC="$HERE"
else
  if [ -d "$SRC/.git" ]; then say "Updating source…"; git -C "$SRC" pull --ff-only -q
  else say "Downloading source…"; mkdir -p "$(dirname "$SRC")"; git clone -q --depth 1 "$REPO" "$SRC"; fi
fi
cd "$SRC"

say "Building Halcyon (release)…"
scripts/make-app.sh >/dev/null

if [ -z "${HALCYON_APPS_DIR:-}" ] && pgrep -xq Halcyon; then say "Quitting the running Halcyon…"; osascript -e 'quit app "Halcyon"' 2>/dev/null || pkill -x Halcyon || true; sleep 1; fi
mkdir -p "$APPS"
rm -rf "$APPS/Halcyon.app"
cp -R build/Halcyon.app "$APPS/Halcyon.app"
say "Installed $APPS/Halcyon.app"

if [ "$WITH_SAVER" = 1 ]; then
  say "Building the screen saver…"
  scripts/make-saver.sh >/dev/null
  mkdir -p "$HOME/Library/Screen Savers"
  rm -rf "$HOME/Library/Screen Savers/Halcyon.saver"
  cp -R build/Halcyon.saver "$HOME/Library/Screen Savers/"
  say "Installed screen saver (System Settings › Screen Saver › Halcyon)"
fi

[ "$LAUNCH" = 1 ] && open "$APPS/Halcyon.app"
say "Done. Look for the drop icon in the menu bar."
