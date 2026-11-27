#!/bin/sh
# Measure each wallpaper while rendering: Halcyon CPU% (one core) + system GPU utilization.
# Usage: scripts/bench.sh [seconds]   (close other GPU-heavy apps for cleaner numbers)
set -eu
cd "$(dirname "$0")/.."
SECS=${1:-15}
BIN=.build/release/Halcyon
swift build -c release --product Halcyon >/dev/null
gpu() { ioreg -r -d 1 -c IOAccelerator | grep -o '"Device Utilization %"=[0-9]*' | head -1 | cut -d= -f2; }
sample_gpu() { # average over $1 seconds
  t=0; n=0; i=0
  while [ $i -lt "$1" ]; do v=$(gpu); t=$((t + ${v:-0})); n=$((n + 1)); i=$((i + 1)); sleep 1; done
  echo $((t / n))
}
echo "idle GPU baseline: $(sample_gpu 5)%"
for w in calm-water koi-pond galaxy fireflies; do
  "$BIN" --packs "$PWD/Wallpapers" --wallpaper "$w" --bench "$SECS" > "${TMPDIR:-/tmp}/halcyon-bench.$$" &
  pid=$!
  sleep 3
  g=$(sample_gpu $((SECS - 2)))
  wait $pid
  echo "$(cat "${TMPDIR:-/tmp}/halcyon-bench.$$"), GPU ~${g}%"
done
rm -f "${TMPDIR:-/tmp}/halcyon-bench.$$"
