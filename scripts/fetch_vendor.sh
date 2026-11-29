#!/usr/bin/env bash
# Downloads the libraries the iPhone separation needs into Vendor/ (not in git):
#   - ONNX Runtime for iOS (with the Core ML execution provider), MIT
#   - Eigen 3.4 (header-only, used by demucs.onnx's STFT), MPL-2.0
# Run once before building in Xcode (build_local.sh runs it for you).
set -euo pipefail
cd "$(dirname "$0")/.."
ORT_VERSION=1.24.2
mkdir -p Vendor
cd Vendor

if [ ! -d onnxruntime.xcframework ] || [ ! -f ort-include/onnxruntime_cxx_api.h ]; then
  echo "== 下載 ONNX Runtime ${ORT_VERSION}（iOS）"
  rm -rf ort-tmp onnxruntime.xcframework ort-include
  mkdir ort-tmp
  curl -fL --retry 3 -o ort-tmp/ort.zip "https://download.onnxruntime.ai/pod-archive-onnxruntime-c-$ORT_VERSION.zip"
  (cd ort-tmp && unzip -q ort.zip)
  XC=$(find ort-tmp -name onnxruntime.xcframework -type d | head -1)
  [ -n "$XC" ] || { echo "壓縮檔裡沒有 onnxruntime.xcframework" >&2; exit 1; }
  mv "$XC" onnxruntime.xcframework
  HDR=$(find ort-tmp onnxruntime.xcframework -name onnxruntime_cxx_api.h | grep -v simulator | head -1)
  [ -n "$HDR" ] || { echo "找不到 onnxruntime_cxx_api.h" >&2; exit 1; }
  mkdir ort-include && cp "$(dirname "$HDR")"/*.h ort-include/
  rm -rf ort-tmp
fi

if [ ! -f eigen/Eigen/Dense ]; then
  echo "== 下載 Eigen 3.4.0"
  rm -rf eigen eigen-3.4.0
  curl -fL --retry 3 -o eigen.tar.gz "https://gitlab.com/libeigen/eigen/-/archive/3.4.0/eigen-3.4.0.tar.gz"
  tar xzf eigen.tar.gz && mv eigen-3.4.0 eigen && rm eigen.tar.gz
fi
echo "Vendor 好了：$(ls)"
