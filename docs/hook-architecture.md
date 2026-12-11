# 掛接層設計與 OTA 相容性（第 1 版，2026-12-11）

範圍：在官方 Gadget 韌體（鎖定 `799c86f`）＋本專案 patches 0001–0007 之上，用官方擴充勾做一層零改上游的掛接骨架，並落地第一個掛件 `passport.wifi_status`。方向定案：不另起一套韌體，功能持續往這層掛；設計必須相容 OTA（新功能靠 OTA 送進來，不能是砍掉 OTA 的改法）。

基準：SDK 工作樹 `boss-desk/out/muse-recon-2026-12-10/gadget-check/muse-gadget-sdk`（含 0001–0008，僅 `esp32/CMakeLists.txt`、3 檔 0001–0007 目標檔有修改，掛接 component 為新增目錄）。行號以該工作樹為準，`esp32/` 為前綴省略基準；`noise_control.cpp` 行號含 0001–0007 已套用狀態。實機證據在 `boss-desk/out/muse-recon-2026-12-10/gadget-flash/debug-20261211/`（`build-fix6.log`、`flash-fix6.log`、`serial-fix6-idle-redacted.log`、`FIX6.md`）。

## 結論

- **掛接層用官方 `PRODUCT_CONTROL_*` 擴充勾**（`esp32/docs/product-integration.md`）：新增一個指令專用 component `passport_hooks`＋`esp32/CMakeLists.txt` 三行 `set()`。`noise_control.cpp`、`app.c`、boards 檔案全不改。加一個新功能改 **1 個檔案 2 處**（`passport_hooks.inc` 內加 handler＋註冊表加一行），不需要動上游任何檔案；匯出為獨立 patch（`patches/0008-...`），可單獨 revert。
- 第一個掛件 **`passport.wifi_status`**（同步唯讀 Wi-Fi 診斷，JSON 小包）：建置＋刷機＋閒置註冊實測通過。`sent link.register (1064 bytes)`（基線 787 bytes，差 +277 恰為一條宣告大小）且 `link.register acked`；heartbeat `int=31K/6K dma=24K/6K` 與 FIX5 基線相同，常駐 RAM 成本實測為零。實際 `link.invoke` 呼叫須由 Muse 端觸發，待 Boss 在場驗（見 §4.3）。
- **OTA 相容：能開，partition 與簽名都不用改。** 實測 OTA-enabled 建置（`CONFIG_HOMEHUB_OTA_ENABLED=y`＋`CONFIG_HOMEHUB_OTA_BOOT=y`）：signed bin 仍 3,674,112 bytes（與關閉版相同，槽位餘量 389,120 bytes 不變），partition-table.bin 與基線位元組相同。RAM 成本的正確解法是上游現成的 `HOMEHUB_OTA_BOOT`（下載改在獨立開機、session 尚未佔 RAM 時跑），不需要停 session 硬擠。真正 OTA 觸發流程（伺服器給 image URL）留待 Boss 在場測，完整流程見 §5.4。

## 1. 現有掛接面盤點（證據）

### 1.1 指令宣告與分派（commands_v2 路徑）

- **宣告組裝**：`link.register` 的 JSON 在 `main/noise_control.cpp:2029` 的 `build_register_json()` 組裝；基底宣告用 `add_command()`（定義 `noise_control.cpp:1999`：寫入 `description`＋`required`／`optional` 兩物件）逐條加入，`commands_v2` 物件在 `noise_control.cpp:2455` 掛進 `params`；印出緩衝上限 8192 bytes（`noise_control.cpp:2463` 起的 preallocated 迴圈）——這是加掛件的總預算。也註冊在另一處呼叫點（`:4487` 亦呼叫 `build_register_json()`，兩條路共用同一個組裝函式）。
- **AI Passport 實際宣告的兩個指令**：`device.health`（`noise_control.cpp:2080`）、`device.guide`（`noise_control.cpp:2086`），無條件宣告；其餘 `display.*`／`face.set`／`voice.configure`／`sensors.read`／`camera.capture`／`device.discover`／`net.forward` 都被 SPIRAM／tunnel 等建置旗標擋住（`docs/firmware-extensibility.md` §3.2 已盤點，行號同源）。
- **執行分派**：`handle_invoke_request()`（`noise_control.cpp:2704`）順序為：`PRODUCT_CONTROL_INVOKE` 官方擴充勾（`noise_control.cpp:2762-2763`，在 `device.health`／`device.guide` 本地處理與 `s_command_cb` 回呼之前）→ 本地 `device.*` → `s_command_cb`（=`app.c:3884` 的 `on_ws_command`，在 `app.c:5405` 與 `app.c:5655` 註冊）。結果一律經 `queue_result()`（`noise_control.cpp:2478`）非同步送出，stale session 的結果由共用 sender 丟棄。
- **官方擴充勾的三個接點**（`esp32/docs/product-integration.md:24-26,109-134`）：宣告（`noise_control.cpp:2451-2452` 的 `PRODUCT_CONTROL_REGISTER_COMMANDS(commands)`）、分派（`:2762`）、實作尾段含入（`:2500-2501` 的 `#include PRODUCT_CONTROL_EXTENSION_IMPL`，位置在 `queue_result()` 之後，所以掛件可呼叫 `add_command()`／`string_param()`／`queue_result()`）。標頭含入點在 `noise_control.cpp:83-85`（`extern "C"` 區塊之外，SDK 標頭之後）。
- **改版前「加一條指令要改幾個檔案」**：走 patch 路 = 改 `noise_control.cpp`（宣告）＋`app.c`（handler），兩個都是 0001–0007 已動過的大檔，每次跟上游都要重整。走官方勾 = 新 component 三檔＋`esp32/CMakeLists.txt` 三行，一次到位，之後每個掛件只動 component 自己的 `.inc`。

### 1.2 設定持久化（NVS）

- 現況兩個 namespace：`homehub`（`main/config_store.c:56` 的 `NS = "homehub"`，管連誰、認誰：Wi-Fi 清單、token pair、device key）與 `muse`（`components/muse/muse_owner_keys.h:28` 的 `MUSE_SETTINGS_NS "muse"`，管畫面聲音：音量、亮度、休眠、Wi-Fi/BLE 開關）。細節見 `docs/firmware-extensibility.md` §3.5。
- **自有設定放哪**：新開 namespace **`passport`**（NVS namespace 上限 15 字元，夠用）。理由：`homehub` 的 key 空間由上游 `config_store.c` 的 `WIFI_KEYS` 等清單定義（`docs/multi-wifi-howto.md` §1.1），塞自有 key 有被上游未來命名撞上、或被工廠重置路徑誤刪的風險；`muse` 同理是上游 UI 層的。`passport` namespace 與上游零交集，OTA 換版後照常讀得到。
- **OTA 後設定是否保留**：partition 上 `nvs` 是獨立 data 分區（`partitions_muse_8mb.csv:19`，`0x11000`、`0xC000`），OTA 只寫 `ota_0`／`ota_1` app 槽與 `otadata`（`:20-23`），不碰 `nvs`。所以 `homehub`、`muse`、`passport` 三個 namespace 的設定 OTA 後全保留。USB 刷機不 erase 時同理保留（既有行為）；`esptool erase-flash` 或工廠重置才會清（工廠重置的刪除清單在 `config_store.c`，只刪 `homehub` 命名空間內定義的 key——`passport` namespace 不在清單內，§2.4 記錄此語意，未來掛件若有敏感設定需自行在重置路徑清理或接受殘留）。
- key 命名慣例建議：短小寫＋點或底線，總長 ≤15 字元（如 `ver`、`wifi.diag`）；同一掛件的 key 集中在該掛件的 handler 附近定義。

### 1.3 建置接點

- **board overlay**：`devices/sdkconfig.muse-ai-passport` 是 AI Passport 的板級設定（最後載入）；`tools/muse/board.sh:113` 映射 `ai-passport → profile=ai-passport, target=esp32c3`，建置目錄固定 `build-muse-ai-passport`，defaults 串為 `sdkconfig.defaults;devices/sdkconfig.muse;devices/sdkconfig.muse-ai-passport`。
- **components 組織**：`esp32/components/*` 各自一個 ESP-IDF component（`idf_component_register`）；`main/CMakeLists.txt` 的 `GADGET_REQUIRES` 決定連結，`PRODUCT_CONTROL_COMPONENT` 一旦設定會被自動 append 進 requirements（`main/CMakeLists.txt:120-130`），並把 header／impl 名稱定義成 `main` 的編譯旗標（`main/CMakeLists.txt:225-228`）。建置屬性經 `cmake/project.cmake:58` 傳遞，`idf_build_set_property` 在 `project()` 之前完成，所以三個 `set()` 必須在 include `project.cmake` 之前（`esp32/CMakeLists.txt:23` 之前）。
- **哪種加法最不碰上游**：指令專用 component 可零 source 檔（`esp32/docs/product-integration.md:35-38` 明示）：`idf_component_register(INCLUDE_DIRS "include")`，實作以 `.inc` 形式編入 `noise_control.cpp` 一次。我們的 `passport_hooks` 即此型：對上游的修改只有 `esp32/CMakeLists.txt` 三行（+註解）。改 `board.c`（`components/muse/boards/board_ai_passport.c`）做板級註冊是另一條路，但它不提供指令宣告／分派接點，仍要再改 `noise_control.cpp` 或 `app.c`，不採。
- **對 rebase 上游的影響**：上游 main 已把 portable 函式庫搬到 `xplat/`（`docs/own-muse-bot-plan.md` §5，`04b5030`，168 檔；本鎖定點 `799c86f` 已含 `xplat/`，`noise_control.cpp` 的 `<xplat/noise/...>` 含入即其證）。`esp32/components/` 不在搬移範圍，`passport_hooks` 不引用 portable 層；`esp32/CMakeLists.txt` 三行在檔案頂部、與版本函式無關，rebase 衝突面趨近零。0008 已實測**單獨套在乾淨 `799c86f` 上可 apply**（與 0001–0007 正交），跟版時衝突只可能來自上游改 `esp32/CMakeLists.txt` 頂部或 `components/` 目錄慣例變更。

### 1.4 OTA 現況

- **Partition 已是雙槽 OTA 佈局**：`partitions_muse_8mb.csv:19-25`——`nvs`（`0x11000` / `0xC000`）、`otadata`（`0x1D000` / `0x2000`）、`phy_init`、`ota_0`（`0x20000` / `0x3E0000`）、`ota_1`（`0x400000` / `0x3E0000`），各槽 4,063,232 bytes。現行韌體 3,674,112 bytes，餘量 389,120 bytes（約 380 KB，9.6%）。overlay 在 `devices/sdkconfig.muse-ai-passport:34` 指定此表。USB 刷機的 flash_args 同時寫 bootloader、`0x10000` partition-table、`0x1D000` `ota_data_initial.bin`、`0x20000` app（建置 log 可見），即雙槽與 otadata 已在服役中，只是**現在的韌體不接受 OTA 更新**（下）。
- **OTA 程式路徑**：共用引擎在 `main/ota.c`（`CONFIG_HOMEHUB_OTA_ENABLED` 守衛下載實作，見 §5.2），產品掛件只能呼叫它、不得複製（`esp32/docs/product-integration.md:74-76` 明示）；標頭 `main/ota.h`。入口有三：BLE 配對的 `ota_url`（`app.c:2252` 的 `start_wifi_join_ota_if_requested`，配對中先加入 Wi-Fi 再下載）、BLE `device.ota` 動作（`app.c:3202`）、產品遠端指令用的 `app_start_remote_ota()`（`app.h:43`、`app.c:524`，經它進 `ota_start_or_restart()`，`ota.h:105`）。任務清單提到的 `image_fetch.c` 與 OTA 無關——它是 `display.*` 的 JPEG 下載（`app.c` 的 draw 路徑），OTA 下載走 `ota.c` 的 http client 串流寫入（分塊常數 `ota.c:252-253`），勿混淆。
- **關閉 OTA 的原文理由**：`devices/sdkconfig.muse-ai-passport:35-36`——註解「An update's download would need RAM the session already uses; untested here」（下載需要的 RAM 與 session 衝突，在此板未驗證）＋ `CONFIG_HOMEHUB_OTA_ENABLED=n`。全域預設同樣關閉（`sdkconfig.defaults:27-28`「Public builds do not accept OTA updates unless explicitly enabled」）；開關定義在 `main/Kconfig.projbuild:150`（`HOMEHUB_OTA_ENABLED`，預設 n），其 help 明說啟用是建置給「會發佈更新的建置」選的。AI Passport overlay 是刻意推翻通用 Muse overlay 的 `=y`（`devices/sdkconfig.muse:36`）。
- **Secure Boot dev key 的角色**：現行建置是**無硬體 Secure Boot 的簽名方案**——`sdkconfig.defaults:106-115` 的 RSA-3072 dev key（`dev_signing_key.pem`，repo 內共享的開發金鑰）簽 app，`CONFIG_SECURE_SIGNED_ON_UPDATE_NO_SECURE_BOOT=y` 要求每次 OTA 更新驗簽；`CONFIG_SECURE_BOOT_BUILD_SIGNED_BINARIES=y` 讓 USB 刷的 image 也驗得過。結果：我們自己的 image 與 OTA 驗證路徑**天生相容**（同 key 簽名、同一條 `esp_https_ota` 驗證），不用改 partition、不用換 key 才能開 OTA。代價是安全模型弱：dev key 公開，任何人都能簽出可被 OTA 接受的 image——個人單板可接受，艦隊化前要換自有 secret release key（上游註解亦如此建議）。

## 2. 掛接層設計（第 1 版實作）

### 2.1 原則與落地

| 原則 | 落地 |
|---|---|
| 上游檔案零改動或極小改動 | 只改 `esp32/CMakeLists.txt` 三行（`esp32/CMakeLists.txt:20-22` 新增 `set(PRODUCT_CONTROL_*)`）。`noise_control.cpp`、`app.c`、boards 全未動 |
| 獨立 component＋靜態註冊表 | 新 component `esp32/components/passport_hooks/`（`CMakeLists.txt` 指令專用、零 source），註冊表 `s_passport_hooks[]`（`passport_hooks.inc:148`）為 `const` 陣列：`{name, help, handler}` |
| 常駐 RAM 趨近零 | 註冊表在 flash（`const`）；handler 用完即放（`wifi_known_snapshot()` 的 ~3 KB heap 複本讀完即 `wifi_known_drop()` 歸還，drop 內含密碼抹除）。實測 heartbeat 與基線相同（§4） |
| 設定走自有 NVS namespace | 預約 `passport`（§1.2）；第 1 版掛件唯讀，不寫設定，先把 namespace 慣例定下來 |
| 每功能一個 patch、可單獨 revert | 0008 已匯出（§2.3）；之後每個掛件 = 它自己的一包 patch，只動 `passport_hooks.inc`（＋必要的自有設定 key） |
| 與 0001–0007 正交 | 0008 碰 `esp32/CMakeLists.txt`＋新增目錄；0001–0007 碰 `noise_control.cpp`、`muse_audio.c`、`muse_chat_link.c`。實測 0008 可單獨套乾淨 `799c86f`（§2.3） |

### 2.2 檔案構成

- `esp32/CMakeLists.txt:20-22`：三行 `set()`（component 名、header 名、impl 名），必須在 include `project.cmake`（同檔 `:23`）之前。
- `esp32/components/passport_hooks/CMakeLists.txt`：`idf_component_register(INCLUDE_DIRS "include")`，指令專用零 source（官方範式）。component 由 `main` 在 requirements 展開時依名解析（`main/CMakeLists.txt:120-130`），不需要改任何上游 CMake。
- `esp32/components/passport_hooks/include/passport_hooks.h`：宣告 register／invoke 兩函式並定義 `PRODUCT_CONTROL_REGISTER_COMMANDS`／`PRODUCT_CONTROL_INVOKE` 巨集；由 `noise_control.cpp:83-85` 含入（C++ 作用域，SDK 標頭之後）。
- `esp32/components/passport_hooks/include/passport_hooks.inc`：編入 `noise_control.cpp:2500-2501`（`queue_result()` 之後，故可見 `add_command()`、`queue_result()` 與 `TAG`）。內容：掛件 handler 們＋`s_passport_hooks` 註冊表（`passport_hooks.inc:148`）＋register／invoke 兩函式（`:164`、`:173`）＋SAFE mode 守衛（`CONFIG_MUSE_BOOTGUARD_SAFE_LINK_QUIET` 開啟且處 SAFE 時，register 不宣告、invoke 不接管——對齊 `noise_control.cpp` 的 SAFE 剔除語意）。main 的 C 標頭（`wifi_known.h`／`wifi_mgr.h`）以 `extern "C" { }` 含入（`passport_hooks.inc:31-34`），否則 C++ TU 會以 mangled 名連線失敗（首建實測錯誤，已修）。

### 2.3 Patch 形態

`patches/0008-passport-hooks-wifi-status-ai-passport.patch`（12,112 bytes，SHA-256 `b35e0d6e…d2b6`）：`esp32/CMakeLists.txt`＋`passport_hooks` 三檔。驗證：乾淨 `799c86f` 依序 apply 0001→0008（每步 `--check`）後，七個受影響檔案與實際建置 tree `cmp` 皆 identical；0008 單獨 apply 於淨樹亦成功。

## 3. 第一個掛件：passport.wifi_status

### 3.1 命名

指令名定為 **`passport.wifi_status`**，不用 `wifi.status`。理由：保留前綴 `system.`／`file.`／`device.`／`link.`（協定面：`system.run`、檔案指令、`device.*` 官方指令、`link.*` 傳輸方法）不可搶已是共識；`wifi.*` 在本韌體已被 BLE 主控台文字協定佔用（`wifi.ssid`／`wifi.pass`／`wifi.connect`／`wifi.forget`，`components/muse/muse_ble.c:262-281`），且是上游未來最可能拿來放真 link 指令的前綴，現在搶下日後必撞。`passport.` 前綴標明產品層、與一切上游命名空間不交集，revert 時宣告整條消失、無殘留語意。代價是名字長一點（register 多 ~30 bytes，可忽略）。

### 3.2 行為與契約

- 同步唯讀經 `link.invoke`：handler 在 session task 執行（沿用回答路徑），不開新 task、不掃描、不連線，立即以 `queue_result()` 回一包 JSON（`passport_hooks.inc:54` 起）。
- 資料來源全用既有查詢介面：目前 SSID／RSSI／channel 與 IP 取自驅動的 `esp_wifi_sta_get_ap_info()`（`passport_hooks.inc:80`）與 `wifi_mgr_get_netif()`＋`esp_netif_get_ip_info()`；連線中狀態用 `wifi_mgr_is_connected()`；加入中的網路名用 `wifi_mgr_joining()`；已存清單用 `wifi_known_snapshot()`（`passport_hooks.inc:105`，heap 複本、用完即放）逐筆輸出 SSID／auth 種類名（`wifi_known_auth_name()`）／hidden／proxy。
- **永不輸出密碼與 proxy 憑證**：清單項目只有 SSID、auth、hidden、proxy 的 type 與（非 off 時）host／port；密碼欄位在 snapshot 複本存在但從不寫入 JSON，`wifi_known_drop()` 歸還前抹除。log 只記一行 `passport hook: wifi_status connected=…`。
- 回包形狀：`{ok:true, payload:{connected, ssid?, rssi_dbm?, channel?, ip?, joining?, saved:[{ssid,auth,hidden,proxy:{type,host?,port?}}], saved_count}}`；讀清單失敗時 `saved_read_failed:true`。典型大小遠小於 1 KB（8 組 × 約 80 bytes）；register 宣告側：help 文字保持一句（`passport_hooks.inc:149-152`），單條宣告約 277 bytes，8 KB register 上限（`noise_control.cpp:2463`）下可掛十餘條。

## 4. 新功能加入 checklist（每次加掛件照抄）

1. **定名**：`passport.<單字或底線名>`，不碰保留前綴，不與既有宣告重名（`noise_control.cpp` 的宣告清單＋本註冊表）。
2. **寫 handler**：在 `passport_hooks.inc` 加一個 `static void passport_<name>_handler(params, generation, request_id)`。同步小指令直接組 `result`（`ok`＋`payload`）呼叫 `queue_result()` 一次；需要非同步時先複製 request_id 與 generation 再開工（borrowed 指標在 handler 返回後失效，見 `esp32/docs/product-integration.md` 產品指令節），禁止在 session task 上阻塞等待（掃描、連線、下載一律不在這裡做）。
3. **查資料只用既有查詢介面**：Wi-Fi 用 `wifi_known_*`／`wifi_mgr_*`，設定用 `passport` namespace，電量用既有 health 路徑。需要 main 的 C 型別／函式時，標頭放進 `.inc` 既有的 `extern "C" { }` 塊（`passport_hooks.inc:31-34`），不要在 header 側另含一份。
4. **登錄一行**：在 `s_passport_hooks[]`（`passport_hooks.inc:148`）加 `{name, help, handler}`。help 一句講完做什麼、不做什麼（給 Muse 判斷何時呼叫用），保持短（register 8 KB 總預算）。
5. **憑證不出閘**：回包與 log 永不含密碼、token、proxy 帳密；快照複本用完即放（`wifi_known_drop()` 自帶抹除）。
6. **RAM 紀律**：handler 暫時配置用完即放，常駐零新增；新增 Wi-Fi／TLS 工作集的掛件（掃描、下載）不在同步 handler 裡起，須先量 heap 再談（本板回合中 largest 約 10 KB，見 `docs/firmware-extensibility.md`）。
7. **匯出獨立 patch**：`git -C <SDK> diff -- esp32/components/passport_hooks > patches/00XX-<name>-ai-passport.patch`（新檔案先 `git add -N`），序號接續；乾淨 `799c86f` 依序 apply 至本包，與建置 tree `cmp` 核對（做法同 FIX5／§2.3）。
8. **建置刷機驗證**：`scripts/build.sh`（token 只注入建置目錄）→ `scripts/flash.sh`（備份 SHA 複驗內建、不 erase）→ 閒置擷取看 `sent link.register (N bytes)` 較基線增量與一條宣告吻合、`link.register acked`、heartbeat 無退化；最後請 Muse 端呼叫新指令一次，確認 log 出現 handler 行且回包正確。

### 4.1 驗證紀錄（第 1 版）

- 建置 exit 0（`build-fix6.log`，無 token 字串）；首建曾因 C++ mangled 連線失敗（`wifi_mgr_*` 未符號），以 `extern "C"` 含入修正後通過——checklist 第 3 步即此教訓。
- 刷機 exit 0 未 erase（`flash-fix6.log`，備份 `375205e7…` 複驗通過，四分區 Hash verified）。韌體 SHA-256 `8f6f638a…879f`，signed bin 3,674,112 bytes（與 0001–0007 版同大小，餘量仍 389,120）。
- 閒置 70 秒（`serial-fix6-idle-redacted.log`）：`sent link.register (1064 bytes)`（基線 787，`+277` ≈ 一條宣告）、`link.register acked` ×1、heartbeat 穩定 `int=31K/6K dma=24K/6K`、無 `CAN'T`／`turn failed`。二進位字串核對含 `passport.wifi_status` 與 handler log 格式。
- **未驗**：Muse 端實際呼叫 `passport.wifi_status` 的回包（handler 未在實機執行過）。待 Boss 在場：在與裝置的對話請 Muse 呼叫該指令，裝置 log 應出現 `passport hook: wifi_status connected=…`，回包含目前 SSID／RSSI 與已存清單。

## 5. OTA 相容性結論與測試流程

### 5.1 能不能開：一句話

**能開，且不用改 partition、不用換簽名 key、不用砍任何掛接設計。** 需要的只有兩個 Kconfig＋（為了 RAM）一個上游現成的開機模式。三項實測證據在 §5.2、§5.3。

### 5.2 Partition 與簽名（不用改）

- Partition 維持 `partitions_muse_8mb.csv`（雙槽各 4,063,232 bytes，§1.4）。本輪三個建置（0001–0007 基線、＋0008 掛件、OTA-enabled）的 `partition-table.bin` 皆同一 SHA-256（`67b8fece…40b2`，`cmp` identical）——開 OTA 與掛掛件都不觸碰它。
- 簽名：dev key 方案（§1.4）讓 USB image 與 OTA image 走同一驗證。韌體內 `CONFIG_BOOTLOADER_APP_ROLLBACK_ENABLE=y`（建置 sdkconfig）與 `CONFIG_APP_ROLLBACK_ENABLE=y` 已開：OTA 新 image 開機為 PENDING_VERIFY，app 在 `ota_verify_task` 驗證通過後 `esp_ota_mark_app_valid_cancel_rollback()`，失敗由 bootloader 退回舊槽——回滾是現成的，不用自寫。
- otadata 行為：USB 刷機已寫入 `ota_data_initial.bin`（`0x1D000`），指到 `ota_0`；OTA 寫入 `ota_1` 後 bootloader 依 otadata 切槽，PENDING_VERIFY 失敗退回。雙槽互為備援，單次 OTA 失敗不會變磚（下載中斷電則下次開機仍跑舊 image）。

### 5.3 打開 OTA 要改什麼、多少成本（實測）

改兩個 config（建置目錄 sdkconfig 或 overlay，擇一寫入版控）：
`CONFIG_HOMEHUB_OTA_ENABLED=y`（`main/Kconfig.projbuild:150`，預設 n）、`CONFIG_HOMEHUB_OTA_BOOT=y`（`main/Kconfig.projbuild:163`，依賴前者）。本輪直接在建置 sdkconfig 翻這兩個做實測建置（`build-fix6-ota.log`），結果：

- **Flash 成本：signed bin 仍 3,674,112 bytes，與 OTA-off 版位元組級同大小**（unsigned 亦同 3,670,016）；槽位餘量 389,120 bytes 不變。二進位字串確認下載程式（`begin OTA`、`download stalled` 等）在 OTA-on 版存在、OTA-off 版沒有——大小相同是本建置 padding 吸收的結果，量級結論是「OTA 程式碼在此板建置下不吃額外槽位」，不是「零成本」的一般定理。OTA 版 SHA-256 `647f3eea…c264`（未刷機，僅量測；副本未留存於版控樹）。
- **RAM 成本（下載當下）**：OTA 引擎用獨立 task（stack 16,384 bytes，`ota.c:799`）＋分塊緩衝 2,048 bytes（`ota.c:253, 584`）＋HTTP TX 4,096（`ota.c:252, 579`）＋TLS 工作集（mbedTLS 動態緩衝，單筆 record 最大見 FIX5 的 8,365 bytes 配置）＋寫 flash 的工作集。回合中 largest 只剩約 10 KB，這組數字在 session 還活著時**擠不進去**——overlay 註解的警告在「同 session 並行下載」路徑成立。
- **解法是現成的 `HOMEHUB_OTA_BOOT`**：產品遠端更新指令（`app_start_remote_ota` → `ota_start_or_restart()`，`ota.h:94-105`）把請求留在重啟不遺失的 RAM、回覆「restarting」後重啟，下一開機在 control session／BLE／tunnel 尚未佔 RAM 前先把更新跑完（`main/Kconfig.projbuild:163` 的 help 與 `ota.h` 註解明示）。即「下載前停掉 session」由上游做完，我們不用自寫狀態機。注意此模式只涵蓋產品遠端指令路徑；BLE 配對的 `ota_url` 路徑仍在配對 session 內下載（配對當下 session 尚未建滿，另行評估）。第 1 版掛件尚無 `passport.ota` 指令，OTA_BOOT 現在打開也無觸發點——它是「第一個 OTA 掛件」的前置，不是本版必開。
- **若硬走無 BOOT 的同 session 下載**：量化缺口 = OTA task stack 16 KB＋chunk/TX 約 6 KB＋TLS record 配置約 8.4 KB ≈ 30 KB 連續／半連續工作集，對回合中約 10 KB largest 是約 3 倍缺口，無解（除非停 session，相當於自己重寫 BOOT 路）。結論：開 OTA 必帶 BOOT，不走並行下載。

### 5.4 真正 OTA 測試流程（留待 Boss 在場，本輪不執行）

需要伺服器（或本機 https 伺服器）給 image URL，裝置端無法自觸發。完整流程定案如下，之後照做：

1. 建置 OTA-enabled 韌體（§5.3 兩 config），與前一版 SHA 不同、版本字串較新（OTA 預設跳過不比新版的 image，`force` 可繞，見 `ota.h`）。
2. USB 先刷 OTA-enabled 版並驗閒置（`link.register acked`），確認配對在（此版之後才有 OTA 入口）。
3. 加第一個 OTA 掛件 `passport.ota`：handler 只收集 URL＋force，呼叫 `app_start_remote_ota()`（不得直呼 `ota_start`，見 `esp32/docs/product-integration.md:140`），true=已受理（結果經 callback 非同步回）、false=busy 立即回 busy。掛件本身仍走 §4 checklist（唯讀不適用，寫入類需 operation gate，框架已備）。
4. aipc 起 https 伺服器託管 OTA 版 bin（dev key 簽名與裝置一致），Muse 端呼叫 `passport.ota` 給 URL；預期裝置回 `restarting` → 重啟 → 開機先下載寫入另一槽 → 再重啟進新 image → `link.register acked`，log 可見 `begin OTA` 與 `ota download`。
5. 驗收：新版版本字串上線、`passport.wifi_status` 仍在宣告中、Wi-Fi 清單與配對未遺失（NVS 未動）；故意給壞簽名 image 一次，確認 REFUSED 而裝置照常跑舊版。
6. 回滾演練：給一版會在開機即 crash 的 image，確認 bootloader 退回舊槽（PENDING_VERIFY 未被標記 valid）。

本輪未做的僅此流程：步驟 3 的 `passport.ota` 掛件與步驟 4 的伺服器觸發都需 Boss 在場協調（Muse 端呼叫、URL 託管位置）。

## 6. 不確定點與未定案

1. **`passport.wifi_status` 實機回包未驗**（§4.1）：handler 僅建置＋註冊層驗證。Muse 實際呼叫一次才能證回包形狀與真值（RSSI 是否新鮮、清單內容）。
2. **OTA 真流程未跑**（§5.4）：大小與配置已實測，觸發、寫槽、回滾三段皆未實機。尤其 BOOT 模式在 C3 上 retained RAM 的實際行為未驗。
3. **dev key 安全模型**：任何人可簽合法 OTA image。單板自用可接受；艦隊化（多板）前換 secret release key 並確保每台裝置是同一 key 簽的（混 key 的槽會被拒）。
4. **register 預算天花板**：現 1,064／8,192 bytes；掛件累積到十餘條後需把 help 再壓短或刪低價掛件，沒有自動機制。
5. **`passport` namespace 的工廠重置語意未定**（§1.2）：重置不刪此 namespace。未來若有掛件存敏感設定，要嘛在 handler 側提供自清指令、要嘛接受殘留——屆時定案。
6. **行號漂移**：本文行號以 `799c86f`＋0001–0008 工作樹為準；跟上游版後行號會漂，函式名（`build_register_json`、`handle_invoke_request`、`s_passport_hooks`）是穩定錨點。


