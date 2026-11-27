#!/bin/sh
# Remove Halcyon. Restores any Apple Aerial that Halcyon replaced on the lock screen.
#   scripts/uninstall.sh [--keep-data]
set -eu
KEEP=0; [ "${1:-}" = "--keep-data" ] && KEEP=1
SUPPORT="$HOME/Library/Application Support/Halcyon"
say() { printf '\033[1m==>\033[0m %s\n' "$*"; }

APP=""
for p in "$HOME/Applications/Halcyon.app" "/Applications/Halcyon.app"; do [ -d "$p" ] && APP="$p" && break; done

# 1. Put Apple's lock-screen video back (needs the app binary for the restore logic).
if [ -d "$SUPPORT/Backups/aerials" ] && ls "$SUPPORT/Backups/aerials/"*.mov >/dev/null 2>&1; then
  if [ -n "$APP" ]; then
    say "Restoring the Apple Aerial on the lock screen…"
    "$APP/Contents/MacOS/Halcyon" --lockscreen restore || true
  else
    say "Restoring Aerial backups manually…"
    for f in "$SUPPORT/Backups/aerials/"*.mov; do
      mv -f "$f" "$HOME/Library/Application Support/com.apple.wallpaper/aerials/videos/$(basename "$f")"
    done
  fi
fi

# 2. Quit and remove the app, login item and screen saver.
pkill -x Halcyon 2>/dev/null || true
[ -n "$APP" ] && rm -rf "$APP" && say "Removed $APP"
rm -rf "$HOME/Library/Screen Savers/Halcyon.saver" && say "Removed screen saver (if installed)"
defaults delete app.halcyon.Halcyon 2>/dev/null || true
rm -rf "$HOME/Library/Caches/Halcyon"

# 3. Data (your imported wallpapers, recorded loops).
if [ "$KEEP" = 0 ]; then rm -rf "$SUPPORT"; say "Removed $SUPPORT"; else say "Kept $SUPPORT"; fi
say "Halcyon is uninstalled. (A login item, if enabled, disappears with the app.)"
