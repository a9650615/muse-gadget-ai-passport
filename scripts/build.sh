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
mkdir -p "$BUILD_DIR"
python3 - "$SDKCONFIG" "$TOKEN_FILE" <<'PY'
import os, re, sys
sdkconfig, token_file = sys.argv[1], sys.argv[2]
tok = open(token_file).read().strip()
assert tok, "empty token file"
line = f'CONFIG_GADGET_SDK_TOKEN="{tok}"'
if os.path.exists(sdkconfig):
    txt = open(sdkconfig).read()
    if re.search(r'^CONFIG_GADGET_SDK_TOKEN=', txt, re.M):
        txt = re.sub(r'^CONFIG_GADGET_SDK_TOKEN=.*$', line, txt, count=1, flags=re.M)
    else:
        txt += line + "\n"
else:
    txt = line + "\n"
open(sdkconfig, "w").write(txt)
os.chmod(sdkconfig, 0o600)
print("sdkconfig token injected")
PY

# shellcheck disable=SC1091
. "$IDF_PATH/export.sh" >/dev/null 2>&1

cd "$SDK/esp32"
tools/muse/board.sh build ai-passport
BIN="$SDK/esp32/build-muse-ai-passport/muse-gadget.bin"
echo "built: $BIN"
sha256sum "$BIN"
