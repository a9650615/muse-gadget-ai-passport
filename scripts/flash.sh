#!/usr/bin/env bash
# 刷入 AI Passport Muse Gadget 韌體，不 erase（保留 NVS 配對）。
# 刷前複驗 EdgeWeave 原韌體備份 SHA-256，不符即中止。
# 用法：scripts/flash.sh [PORT]   PORT 預設 /dev/ttyACM0
set -euo pipefail

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
# 路徑解析與 build.sh 相同：SDK_DIR/IDF_PATH/IDF_TOOLS_PATH 環境變數優先，
# 其次專案慣例位置（可為 symlink），canonicalize 後再用。
SDK="${SDK_DIR:-$PROJ/upstream/muse-gadget-sdk}"
if [ -z "${IDF_PATH:-}" ]; then
  if [ -f "$PROJ/.tools/esp-idf-v6.0.3/export.sh" ]; then
    IDF_PATH="$PROJ/.tools/esp-idf-v6.0.3"
  else
    echo "error: ESP-IDF v6.0.3 找不到。補法：放到 $PROJ/.tools/esp-idf-v6.0.3（或 symlink），或設 IDF_PATH=。" >&2
    exit 1
  fi
fi
if [ -z "${IDF_TOOLS_PATH:-}" ]; then
  if [ -d "$PROJ/.tools/.espressif" ]; then
    IDF_TOOLS_PATH="$PROJ/.tools/.espressif"
  elif [ -d "$HOME/.espressif" ]; then
    IDF_TOOLS_PATH="$HOME/.espressif"
  else
    echo "error: ESP-IDF tools 找不到。補法：idf_tools.py install，或 symlink 到 $PROJ/.tools/.espressif，或設 IDF_TOOLS_PATH=。" >&2
    exit 1
  fi
fi
SDK="$(readlink -f "$SDK")"
IDF_PATH="$(readlink -f "$IDF_PATH")"
IDF_TOOLS_PATH="$(readlink -f "$IDF_TOOLS_PATH")"
export IDF_PATH IDF_TOOLS_PATH

PORT="${1:-/dev/ttyACM0}"
BACKUP="${AI_PASSPORT_BACKUP:-$HOME/Projects/ai-passport-web/backups/ai-passport-98c377f4c0e8-20261211-005745.bin}"
BACKUP_SHA256="375205e7bcde635a563bbd8c395773ba1a22092eb53b3a38f60c31f05a792332"

[ -d "$SDK" ] || { echo "error: SDK clone 找不到: $SDK。補法：見 build.sh 錯誤訊息或 README（clone 並 apply patches/，或設 SDK_DIR=）。" >&2; exit 1; }
[ -e "$PORT" ] || { echo "error: 序列埠不存在: $PORT。補法：插上板子後 ls /dev/ttyACM* 確認，或傳 PORT 參數指定其他埠。" >&2; exit 1; }
[ -f "$BACKUP" ] || { echo "error: EdgeWeave 原韌體備份遺失: $BACKUP。刷機中止（備份 SHA 複驗是硬性前置）。補法：見 README 安全與備份節還原備份，或設 AI_PASSPORT_BACKUP= 指向正確備份（SHA 必須仍是腳本內釘定的值）。" >&2; exit 1; }
actual="$(sha256sum "$BACKUP" | cut -d' ' -f1)"
[ "$actual" = "$BACKUP_SHA256" ] || { echo "error: backup SHA-256 mismatch: $actual (expected $BACKUP_SHA256)。刷機中止：備份檔已損壞或指錯檔案，勿繼續。" >&2; exit 1; }
echo "backup verified: $BACKUP"
[ -f "$IDF_PATH/export.sh" ] || { echo "error: ESP-IDF v6.0.3 找不到 export.sh: $IDF_PATH（設 IDF_PATH 或放 .tools/esp-idf-v6.0.3）。" >&2; exit 1; }

# shellcheck disable=SC1091
. "$IDF_PATH/export.sh" >/dev/null 2>&1

cd "$SDK/esp32"
tools/muse/board.sh flash ai-passport "$PORT"
