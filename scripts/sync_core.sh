#!/usr/bin/env bash
# Copies the shared C++ core from the Android repo (../ai-stemdj by default).
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${1:-../ai-stemdj}/Core"
DST=StemDJ/Engine/Core
for f in StemEngine BeatTracker Separator Resampler WavIO; do
  cp "$SRC/$f.h" "$SRC/$f.cpp" "$DST/"
done
rm -rf "$DST/third_party/signalsmith" && mkdir -p "$DST/third_party" && cp -r "$SRC/third_party/signalsmith" "$DST/third_party/"
echo "core synced from $SRC ($(git -C "$SRC/.." rev-parse --short HEAD 2>/dev/null || echo ?))"
