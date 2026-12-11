#!/usr/bin/env bash
# 建置 AI Passport Muse Gadget 韌體（官方 tools/muse/board.sh build ai-passport）。
#
# 預備：upstream/muse-gadget-sdk 已 clone 並 apply 全部 patches/：
#   git -C upstream/muse-gadget-sdk apply ../patches/*.patch
# token 只讀自 ~/.config/muse-gadget/sdk_token，只寫進建置目錄的 sdkconfig，
# 不印出、不入 log。
#
# 路徑解析（環境變數優先，其次專案慣例位置；缺失時錯誤訊息指明怎麼補）：
#   SDK_DIR        -> $PROJ/upstream/muse-gadget-sdk（可為 symlink）
#   IDF_PATH       -> $PROJ/.tools/esp-idf-v6.0.3（可為 symlink）
#   IDF_TOOLS_PATH -> $PROJ/.tools/.espressif -> ~/.espressif
# 本機慣例：.tools/ 與 upstream/ 用 symlink 指向 boss-desk 調查目錄的既有
# clone，腳本一律 canonicalize 後再用（建置快取以絕對路徑為鍵）。
set -euo pipefail

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
SDK="${SDK_DIR:-$PROJ/upstream/muse-gadget-sdk}"
if [ -z "${IDF_PATH:-}" ]; then
  if [ -f "$PROJ/.tools/esp-idf-v6.0.3/export.sh" ]; then
    IDF_PATH="$PROJ/.tools/esp-idf-v6.0.3"
  else
    echo "error: ESP-IDF v6.0.3 找不到。補法：把 IDF v6.0.3 放到 $PROJ/.tools/esp-idf-v6.0.3（或 symlink），或設 IDF_PATH=。" >&2
    exit 1
  fi
fi
if [ -z "${IDF_TOOLS_PATH:-}" ]; then
  if [ -d "$PROJ/.tools/.espressif" ]; then
    IDF_TOOLS_PATH="$PROJ/.tools/.espressif"
  elif [ -d "$HOME/.espressif" ]; then
    IDF_TOOLS_PATH="$HOME/.espressif"
  else
    echo "error: ESP-IDF tools 找不到。補法：idf_tools.py install（見 IDF 安裝文件）後重跑，或把 tools 目錄 symlink 到 $PROJ/.tools/.espressif，或設 IDF_TOOLS_PATH=。" >&2
    exit 1
  fi
fi
# canonicalize：.tools/upstream 常常是 symlink、/home 與 /var/home 是同一目錄，
# 既有建置快取以絕對路徑為鍵，混用會被 CMake 以路徑不一致拒絕。
SDK="$(readlink -f "$SDK")"
IDF_PATH="$(readlink -f "$IDF_PATH")"
IDF_TOOLS_PATH="$(readlink -f "$IDF_TOOLS_PATH")"
export IDF_PATH IDF_TOOLS_PATH
TOKEN_FILE="${MUSE_SDK_TOKEN_FILE:-$HOME/.config/muse-gadget/sdk_token}"
BUILD_DIR="$SDK/esp32/build-muse-ai-passport"
SDKCONFIG="$BUILD_DIR/sdkconfig"

[ -d "$SDK" ] || { echo "error: SDK clone 找不到: $SDK。補法：git clone https://github.com/facebookincubator/muse-gadget-sdk $PROJ/upstream/muse-gadget-sdk && git -C $PROJ/upstream/muse-gadget-sdk checkout 799c86f2ef4785d2f6da577400b65825ae059af3 && git -C $PROJ/upstream/muse-gadget-sdk apply $PROJ/patches/*.patch（或設 SDK_DIR=）。" >&2; exit 1; }
[ -f "$IDF_PATH/export.sh" ] || { echo "error: ESP-IDF v6.0.3 找不到 export.sh: $IDF_PATH（設 IDF_PATH 或放 .tools/esp-idf-v6.0.3）。" >&2; exit 1; }
ls "$IDF_TOOLS_PATH"/python_env/*/bin/python >/dev/null 2>&1 || { echo "error: IDF python env 不在 $IDF_TOOLS_PATH/python_env/。補法：. \"\$IDF_PATH/export.sh\" 後 idf_tools.py install，或設 IDF_TOOLS_PATH= 指向已安裝的 tools。" >&2; exit 1; }
[ -r "$TOKEN_FILE" ] || { echo "error: SDK token 檔缺失: $TOKEN_FILE。補法：從 Muse App 複製 token 寫入該檔（權限 600），或設 MUSE_SDK_TOKEN_FILE=。" >&2; exit 1; }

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
