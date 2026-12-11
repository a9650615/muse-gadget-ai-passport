#!/usr/bin/env bash
# 建置 AI Passport Muse Gadget 韌體（官方 tools/muse/board.sh build ai-passport）。
#
# 預備：upstream/muse-gadget-sdk 已 clone 並 apply 全部 patches/：
#   git -C upstream/muse-gadget-sdk apply ../patches/*.patch
# token 只讀自 ~/.config/muse-gadget/sdk_token，只寫進建置目錄的 sdkconfig，
# 不印出、不入 log。
#
# ESP-IDF v6.0.3 路徑（擇一，環境變數優先）：
#   IDF_PATH        -> $PROJ/.tools/esp-idf-v6.0.3 -> boss-desk 調查目錄 fallback
#   IDF_TOOLS_PATH  -> $PROJ/.tools/.espressif    -> boss-desk 調查目錄 fallback
# 2026-12-11 實際建置用的位置是 fallback（boss-desk/out/.../gadget-check/tools/）。
set -euo pipefail

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
# SDK clone 位置：SDK_DIR 環境變數優先，缺省 upstream/muse-gadget-sdk。
# 2026-12-11 實際建置用 boss-desk 調查目錄的 clone：
#   SDK_DIR=~/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/muse-gadget-sdk
SDK="${SDK_DIR:-$PROJ/upstream/muse-gadget-sdk}"
# canonicalize（/home 與 /var/home 是同一目錄的兩個路徑）：既有建置快取裡的
# python 路徑用 /var/home 那條，混用會被 CMake 以路徑不一致拒絕。
FALLBACK_IDF="$(readlink -f "$HOME/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/tools/esp-idf-v6.0.3")"
FALLBACK_TOOLS="$(readlink -f "$HOME/Projects/boss-desk/out/muse-recon-2026-12-10/gadget-check/tools/.espressif")"
if [ -z "${IDF_PATH:-}" ]; then
  if [ -f "$PROJ/.tools/esp-idf-v6.0.3/export.sh" ]; then IDF_PATH="$PROJ/.tools/esp-idf-v6.0.3"; else IDF_PATH="$FALLBACK_IDF"; fi
fi
if [ -z "${IDF_TOOLS_PATH:-}" ]; then
  if [ -d "$PROJ/.tools/.espressif" ]; then IDF_TOOLS_PATH="$PROJ/.tools/.espressif"; else IDF_TOOLS_PATH="$FALLBACK_TOOLS"; fi
fi
export IDF_PATH IDF_TOOLS_PATH
TOKEN_FILE="${MUSE_SDK_TOKEN_FILE:-$HOME/.config/muse-gadget/sdk_token}"
BUILD_DIR="$SDK/esp32/build-muse-ai-passport"
SDKCONFIG="$BUILD_DIR/sdkconfig"

[ -d "$SDK" ] || { echo "missing SDK clone: $SDK (見 README)"; exit 1; }
[ -f "$IDF_PATH/export.sh" ] || { echo "missing ESP-IDF v6.0.3: $IDF_PATH (設 IDF_PATH 或放 .tools/)"; exit 1; }
[ -r "$TOKEN_FILE" ] || { echo "missing token file: $TOKEN_FILE"; exit 1; }

# token 注入建置目錄 sdkconfig（存在則替換 CONFIG_GADGET_SDK_TOKEN，不存在則建最小檔；
# 其餘設定由 board.sh 的 SDKCONFIG_DEFAULTS 補齊）。不印 token。
# 同時釘住 OTA 兩開關：既存建置目錄的 sdkconfig 已把舊值寫死成
# 「# CONFIG_HOMEHUB_OTA_ENABLED is not set」，SDKCONFIG_DEFAULTS 只補缺失
# 符號、不覆寫既存值，所以只改 devices overlay 不會生效。overlay
# (devices/sdkconfig.muse-ai-passport) 是意圖的留痕來源，這裡是讓增量
# 建置也照做的執行點；全新目錄建置時兩者一致。見 docs/hook-architecture.md §5。
mkdir -p "$BUILD_DIR"
python3 - "$SDKCONFIG" "$TOKEN_FILE" <<'PY'
import os, re, sys
sdkconfig, token_file = sys.argv[1], sys.argv[2]
tok = open(token_file).read().strip()
assert tok, "empty token file"
settings = {
    "CONFIG_GADGET_SDK_TOKEN": f'CONFIG_GADGET_SDK_TOKEN="{tok}"',
    "CONFIG_HOMEHUB_OTA_ENABLED": "CONFIG_HOMEHUB_OTA_ENABLED=y",
    "CONFIG_HOMEHUB_OTA_BOOT": "CONFIG_HOMEHUB_OTA_BOOT=y",
}
txt = open(sdkconfig).read() if os.path.exists(sdkconfig) else ""
for key, line in settings.items():
    pat = rf'^{key}=.*$|^# {key} is not set$'
    if re.search(pat, txt, re.M):
        txt = re.sub(pat, line, txt, count=1, flags=re.M)
    else:
        txt += line + "\n"
open(sdkconfig, "w").write(txt)
os.chmod(sdkconfig, 0o600)
print("sdkconfig token + OTA switches injected")
PY

# shellcheck disable=SC1091
. "$IDF_PATH/export.sh" >/dev/null 2>&1

cd "$SDK/esp32"
tools/muse/board.sh build ai-passport
BIN="$SDK/esp32/build-muse-ai-passport/muse-gadget.bin"
echo "built: $BIN"
sha256sum "$BIN"
