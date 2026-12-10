#!/usr/bin/env bash
# 建置 AI Passport Muse Gadget 韌體。
# 預備：upstream/muse-gadget-sdk 已 clone 並 apply 全部 patches/；
# token 讀自 ~/.config/muse-gadget/sdk_token，只寫進建置目錄的 sdkconfig。
set -euo pipefail

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$PROJ/upstream/muse-gadget-sdk"
IDF_PATH="${IDF_PATH:-$HOME/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/tools/esp-idf-v6.0.3}"
export IDF_TOOLS_PATH="${IDF_TOOLS_PATH:-$HOME/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/tools/.espressif}"
TOKEN_FILE="${MUSE_SDK_TOKEN_FILE:-$HOME/.config/muse-gadget/sdk_token}"

[ -d "$SDK" ] || { echo "missing SDK clone: $SDK (見 README)"; exit 1; }
[ -f "$IDF_PATH/export.sh" ] || { echo "missing ESP-IDF v6.0.3: $IDF_PATH (設 IDF_PATH)"; exit 1; }
[ -r "$TOKEN_FILE" ] || { echo "missing token file: $TOKEN_FILE"; exit 1; }

# shellcheck disable=SC1091
. "$IDF_PATH/export.sh" >/dev/null 2>&1

cd "$SDK/esp32"
# NOTE: token 注入（寫進建置目錄 sdkconfig 的 CONFIG_GADGET_SDK_TOKEN）
# 由維護流程在執行 board.sh 前完成，細節見修復輪報告；本腳本不印 token。
tools/muse/board.sh build ai-passport
BIN="$SDK/esp32/build-muse-ai-passport/muse-gadget.bin"
echo "built: $BIN"
sha256sum "$BIN"
