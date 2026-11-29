#!/usr/bin/env bash
# Copies the shared C++ core from the Android repo (../ai-stemdj by default).
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${1:-../ai-stemdj}/Core"
DST=StemDJ/Engine/Core
for f in StemEngine BeatTracker Separator Resampler WavIO OnnxBackend; do
  cp "$SRC/$f.h" "$SRC/$f.cpp" "$DST/"
done
for t in signalsmith demucs_onnx; do
  rm -rf "$DST/third_party/$t" && mkdir -p "$DST/third_party" && cp -r "$SRC/third_party/$t" "$DST/third_party/"
done
echo "core synced from $SRC ($(git -C "$SRC/.." rev-parse --short HEAD 2>/dev/null || echo ?))"
