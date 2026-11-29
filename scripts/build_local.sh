#!/usr/bin/env bash
# Builds StemDJ for iPhone on this Mac and installs it on the connected iPhone.
#
#   scripts/build_local.sh            build + install on the iPhone (USB or same Wi‑Fi)
#   scripts/build_local.sh --open     only generate the project and open it in Xcode
#
# First time:
#   1. Xcode → Settings → Accounts → add your Apple ID (a free one works).
#   2. iPhone: Settings → Privacy & Security → Developer Mode → on (restart).
#   3. After the first install: Settings → General → VPN & Device Management →
#      trust your Apple ID. A free Apple ID's install runs for 7 days; then run
#      this again.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null; then
  if command -v brew >/dev/null; then
    echo "== 安裝 XcodeGen（產生 Xcode 專案用）"
    brew install xcodegen
  else
    echo "需要 XcodeGen：先裝 Homebrew（https://brew.sh），或 'mint install yonaskolb/xcodegen'" >&2
    exit 1
  fi
fi

# Signing team: $STEMDJ_TEAM, else the team of the first "Apple Development" certificate.
if [ -z "${STEMDJ_TEAM:-}" ]; then
  STEMDJ_TEAM=$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1 || true)
fi
export STEMDJ_TEAM="${STEMDJ_TEAM:-}"
# Bundle id must be unique among all Apple IDs: change it if Xcode says it's taken.
export STEMDJ_BUNDLE_ID="${STEMDJ_BUNDLE_ID:-com.znikang.stemdj}"
export STEMDJ_COMMIT="$(git rev-parse --short=7 HEAD 2>/dev/null || echo local)"

echo "== 產生 StemDJ.xcodeproj（team: ${STEMDJ_TEAM:-未設定}, id: $STEMDJ_BUNDLE_ID）"
xcodegen generate --quiet

if [ "${1:-}" = "--open" ] || [ -z "$STEMDJ_TEAM" ]; then
  if [ -z "$STEMDJ_TEAM" ]; then
    echo "找不到簽章用的 Apple ID 憑證：在 Xcode 裡選 StemDJ → Signing & Capabilities → Team 選你的帳號，再按 ▶ 執行。"
  fi
  open StemDJ.xcodeproj
  exit 0
fi

echo "== 編譯（Release）"
xcodebuild -project StemDJ.xcodeproj -scheme StemDJ -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build -allowProvisioningUpdates \
  -quiet build
APP=build/Build/Products/Release-iphoneos/StemDJ.app

echo "== 安裝到 iPhone"
DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && /(available|connected)/ {for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-/) {print $i; exit}}')
if [ -z "$DEVICE" ]; then
  echo "沒找到 iPhone：用線接上、解鎖、在 iPhone 上按「信任這台電腦」，再跑一次。" >&2
  echo "（app 已編好：$APP）" >&2
  exit 1
fi
xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --device "$DEVICE" "$STEMDJ_BUNDLE_ID" >/dev/null 2>&1 || true
echo "完成。第一次裝：iPhone 設定 → 一般 → VPN 與裝置管理 → 信任你的 Apple ID。"
