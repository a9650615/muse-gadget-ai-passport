#!/usr/bin/env bash
# 刷入 AI Passport Muse Gadget 韌體，不 erase（保留 NVS 配對）。
# 刷前複驗 EdgeWeave 原韌體備份 SHA-256，不符即中止。
# 用法：scripts/flash.sh [PORT]   PORT 預設 /dev/ttyACM0
set -euo pipefail

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
# SDK clone 位置：SDK_DIR 環境變數優先，缺省 upstream/muse-gadget-sdk（見 build.sh）。
SDK="${SDK_DIR:-$PROJ/upstream/muse-gadget-sdk}"
# canonicalize（見 build.sh）：避免 /home 與 /var/home 路徑不一致被拒絕。
FALLBACK_IDF="$(readlink -f "$HOME/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/tools/esp-idf-v6.0.3")"
FALLBACK_TOOLS="$(readlink -f "$HOME/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/tools/.espressif")"
if [ -z "${IDF_PATH:-}" ]; then
  if [ -f "$PROJ/.tools/esp-idf-v6.0.3/export.sh" ]; then IDF_PATH="$PROJ/.tools/esp-idf-v6.0.3"; else IDF_PATH="$FALLBACK_IDF"; fi
fi
if [ -z "${IDF_TOOLS_PATH:-}" ]; then
  if [ -d "$PROJ/.tools/.espressif" ]; then IDF_TOOLS_PATH="$PROJ/.tools/.espressif"; else IDF_TOOLS_PATH="$FALLBACK_TOOLS"; fi
fi
export IDF_PATH IDF_TOOLS_PATH

PORT="${1:-/dev/ttyACM0}"
BACKUP="${AI_PASSPORT_BACKUP:-$HOME/Projects/ai-passport-web/backups/ai-passport-98c377f4c0e8-20261211-005745.bin}"
BACKUP_SHA256="375205e7bcde635a563bbd8c395773ba1a22092eb53b3a38f60c31f05a792332"

[ -d "$SDK" ] || { echo "missing SDK clone: $SDK"; exit 1; }
[ -f "$BACKUP" ] || { echo "missing backup: $BACKUP"; exit 1; }
actual="$(sha256sum "$BACKUP" | cut -d' ' -f1)"
[ "$actual" = "$BACKUP_SHA256" ] || { echo "backup SHA-256 mismatch: $actual (expected $BACKUP_SHA256)"; exit 1; }
echo "backup verified: $BACKUP"
[ -f "$IDF_PATH/export.sh" ] || { echo "missing ESP-IDF v6.0.3: $IDF_PATH"; exit 1; }

# shellcheck disable=SC1091
. "$IDF_PATH/export.sh" >/dev/null 2>&1

cd "$SDK/esp32"
tools/muse/board.sh flash ai-passport "$PORT"
