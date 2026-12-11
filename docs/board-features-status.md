# 板子功能狀態（2026-12-11 FIX7）

範圍：`docs/firmware-extensibility.md` 第二部分設計 + `docs/hook-architecture.md` §4/§5
盤點中「設計已就緒但尚未實作」的項，本輪一次做完並實機驗證；
剩下必須 Boss 本人在場的觸發測試整理在最後的操作卡。

基準：上游 `799c86f` + patches 0001–0010；裝置現行韌體 SHA-256
`459bc90f0f3b4fc99a7a800bfbb0f0bb3d014e43b8d7912c4aec36a4be4895be`
（signed bin 3,674,112 bytes，與 FIX6 同大小，槽位餘量 389,120 bytes 不變；
partition-table SHA `67b8fece…40b2` 與基線 identical）。
實機證據在 `boss-desk/out/muse-recon-2026-12-10/gadget-flash/debug-20261211/`
（`FIX7.md`、`build-fix7.log`、`flash-fix7.log`、`serial-fix7-*.log`）。
其後增量（0011 資訊卡、0012 本機注入、0013 板子自發回合 `passport.ask`）見 `docs/show-card.md`；0013 時間線與模擬器評估見 `docs/FIX10.md`；實體 debug 一條龍見 `docs/debug-workflow.md`。

## 狀態總表

| 項 | 狀態 | patch |
|---|---|---|
| 項1 L3 健康檢查 fallback（連上但不能用時換網路） | 完成並建置＋刷機驗證；**L3 觸發切換未實機測到**（aipc 無法在不擾亂家用網路下製造假熱點，缺口見 §1.3；L2 層級的假網路加入/回線已實測） | 0009 |
| 項2 `passport.ota` 掛件 + OTA_ENABLED/OTA_BOOT 開啟 | 完成並實機驗證（註冊宣告含兩掛件、開機無殘留 OTA 請求誤觸發）；**真正 OTA 下載觸發待 Boss 在場**（操作卡 §4） | 0010 |
| 項3 OTA 託管預備（TLS 查證＋方案評估＋操作卡） | 完成（僅查證與準備，未對外開啟任何新服務） | —（文件） |
| 即時語音、display.*、face.set、voice.configure、tunnel（SPIRAM 依賴） | 未做，原因維持盤點結論：本板無 PSRAM，低可行（firmware-extensibility §3.2/§3.6） | — |
| 回覆 options widget 原生顯示（標記清理＋擷取＋LVGL 卡） | 完成並本機序列驗證（8/8）；選項送出未做（需按鍵 UX＋雲端驗證），`widget.state_updated` 未接（見 `docs/native-card-support.md`） | 0015 |
| 主動漫遊階段二（§2.2 連線中弱訊號換網路） | 未做，選做維持：需要背景掃描與遲滯判斷，本輪 L3 狀態機沒有順手可含的實測方法，留在 §2.2 原案 | — |
| voice toggle 編譯選項（`MUSE_VOICE_NOTE_TOGGLE`） | 未做，Boss 未要求 | — |

## 項1：L3 健康檢查 fallback（patch 0009）

### 行為

已連上某組網路並配對完成，但 Muse 的 VM session 與 API 皆無應答滿
**120 秒**（沿用試用期的 `WIFI_TRIAL_US` 判準：`noise_ctrl_is_connected()`
或 `vm_api_last_answer_us() >= 加入時間`）時，判定該網路「連得上但不能用」
（captive portal／無外網／DNS 壞），排除它改試清單中下一組：

- 試探前用既有 `wifi_known_snapshot()` 快照整張清單；
- `wifi_mgr_disconnect()` 後以 `join_saved_networks(..., exclude_ssid)` 加入（排除目前這組）；
- 換到的新網路同樣有 120 秒寬限，Muse 應答即接受新順序——join 成功本來就會把
  新網路搬到第一位，壞網路相對降序（**不刪除，保留在清單**），後續 JOIN_ANY 照常；
- 在同一輪又判定不能用，就加入本輪排除名單繼續探下一組（join 的單一
  `exclude_ssid` 參數一次只排除一組，靠迴圈逐組排除，輪數以快照組數為上限防乒乓）；
- 全部試完或無下一組：`wifi_known_put_back()` 還原原順序，冷卻 5 分鐘後再判，
  避免一輪壞網路洗掉好順序；
- 試用期網路（配對新增、trial 進行中）不插手，歸既有 `wifi_trial_tick()`；
- 人在裝置端手動改網路（`app_wifi_set_credentials`）或刪網路（`app_wifi_forget`）
  會結束本輪探測並丟棄快照（不還原），與 trial「人的修改 revert 永遠蓋不掉」一致。

落點與成本：新函式 `wifi_health_tick()` 在 `app.c` 的 `wifi_trial_tick()` 旁，
heartbeat 每輪呼叫（`wifi_trial_tick()` 之後）。常駐 static 約 100 B
（快照指標、壞網路名、排除索引 ≤8B、cooldown 時間戳）；快照與 join 清單沿用既有
heap 暫時配置，零新增大緩衝。`join_saved_networks` 只加一個 `exclude_ssid` 參數
（`NULL`=不排除，既有 4 個呼叫端行為不變；OTA boot 的 join 也傳 `NULL`）。
`wifi_known.c`／`wifi_mgr.c`／keeper 未改。

### 驗證

- 建置 exit 0（`build-fix7.log`，全文 `mgst_` 計數 0）。
- 刷機後閒置：`sent link.register (1716 bytes)`、`link.register acked`、
  heartbeat 穩定（§2.2），L3 tick 在健康網路上不誤觸發（log 無 `Wi-Fi health` 警告行）。
- **L2 假網路實測**（序列埠三行加一組不存在的 SSID `FIX7-NOSUCH-AP`，再 `>wifi.forget=` 清除）：
  裝置最終仍以 `CHT8506` 上線註冊，未失聯（細節與 log 行見 `FIX7.md`）。
  這條驗的是既有「加入失敗」fallback 與手動路徑不弄壞清單；fake SSID 從未 L2 連上，
  所以沒有走到 L3 判定——**L3 的 SUSPECT→PROBE_NEXT 切換本身本輪未實機觸發**。

### 未實測缺口（明說）

L3 的觸發條件是「能連上、拿到 IP、但 VM 無應答」。要在 aipc 上製造需要一顆
AP 熱點（給 DHCP、不通外網）且不能影響 Boss 家用網路的正常註冊：aipc 只有一張
Wi-Fi 網卡（`wlp194s0`，正連 `CHT8506`，本 session 就跑在這台上），用它開 AP 或
改路由都會擾亂 aipc 自身連線；家裡路由器也沒有可控的第二 SSID/防火牆可借。
因此本輪**沒有**假熱點，L3 切換路徑的實機證據缺這一塊。程式邏輯與已在生產用的
`wifi_trial_tick()` 同構（同判準、同快照基礎設施、同 operation gate），但這不等於
實測證據。真正的 L3 實測要在 Boss 在場、能接受短暫切網時做：用手機熱點開
「連得上但不通外網」的 AP（或在熱點關掉行動數據只給 Wi-Fi），序列埠三行加進清單後
等 ≥120 秒，看 log 出現 `Wi-Fi health: ... probing` 並回到 `CHT8506` 註冊
（操作卡 §4.3）。在那之前，L3 狀態機對單網路家庭場景的影響僅限於：唯一網路真的
「連上但不能用」滿 120 秒時，它會排除自己、試探（無下一組）→ 還原快照 → 冷卻，
log 留痕，不刪網路、不鎖死。

## 項2：passport.ota 掛件 + OTA 開啟（patch 0010）

### 行為

- 新掛件 **`passport.ota`**：handler 只收集 `url`（必填）＋`force`（選填，預設
  false），呼叫 `app_start_remote_ota()`（不得直呼 `ota_start`，見
  `esp32/docs/product-integration.md`），走掛接層既有的 operation gate：
  取得 gate 回 `false` → 立即回 `{accepted:false, error:"busy"}`；
  受理回 `true` → 終局結果經 callback 非同步回一包
  `{accepted:true, result:"restarting|applied|failed|refused|skipped|unsupported", detail?, new_version?, running_version?}`。
  寫入類掛件因此與 BLE 配對／重置／回滾共用同一把操作閘，不會並行改設定狀態。
  URL 本身不入 log（簽名 URL 的 token 在 query 裡），只記 host。
- 建置 config 開啟並留痕（兩處，缺一不可）：
  - `esp32/devices/sdkconfig.muse-ai-passport` overlay 改
    `CONFIG_HOMEHUB_OTA_ENABLED=y`＋`CONFIG_HOMEHUB_OTA_BOOT=y`
    （意圖的版控來源，隨 patch 0010 留痕）；
  - `scripts/build.sh` 注入步驟同步釘住這兩行到建置目錄 sdkconfig——實測發現
    既存建置目錄的 sdkconfig 已把舊值寫成 `# CONFIG_HOMEHUB_OTA_ENABLED is not set`，
    ESP-IDF 只補缺失符號不覆寫既存值，只改 overlay 不會生效（第一版建置實證 OTA
    字串缺席，釘住後重建才編入 `begin OTA`／`ota download`）。
- 效果：遠端更新改在獨立開機跑（`OTA_BOOT`，下載在 session 佔 RAM 之前完成，
  `app_start_remote_ota`→重啟→開機先下載），不走同 session 並行下載
  （hook-architecture §5.3 量過：需約 30 KB 工作集，回合中 largest 只剩約 10 KB，無解）。
  partition-table 與基線位元組相同（`67b8fece…`），簽名沿用 dev key，槽位餘量
  389,120 bytes 不變。

### 驗證（已做）

- 建置 exit 0，OTA 下載程式字串確認編入（`begin OTA`、`ota download`、`download stalled`）。
- 刷機 exit 0、未 erase（備份 SHA `375205e7…` 複驗通過）：
  新韌體 SHA **`459bc90f…895be`**（副本 `muse-gadget-fix7-459bc90f.bin` 在 debug 目錄）。
- 閒置 80 秒：`sent link.register (1716 bytes)`（FIX6 一掛件版 1064，增量 +652
  恰為 `passport.ota` 一條宣告含參數 schema），`link.register acked` ×1，
  heartbeat 穩定 `int=30K/12K`（FIX6 基線 `int=31K/6K`，量級相同），
  `setup=done`、`first: CHT8506`——配對與已存 Wi-Fi 未遺失。
- 開機段無 `begin OTA`、無 OTA boot 下載嘗試：刷機後沒有殘留的 OTA_BOOT
  retained 請求會誤觸發下載（本輪從未呼叫 `passport.ota`）。
- **未做**：真的觸發一次 OTA（觸發點在 Muse 雲端，Boss 不在場不測，按指示）。

## 項3：OTA 託管預備（查證結論＋操作卡）

裝置端 OTA 下載的 TLS 要求（`esp32/main/ota.c` 實讀）：

- **只接受 https**：`is_https()` 前綴檢查（`ota.c:266`），非 https URL 在下載前以
  `OTA_RESULT_REFUSED` 拒絕；每一跳 redirect 也先檢查仍是 https 才跟隨
  （`open_following_redirects`，`ota.c:454-490`），ESP-IDF v6.0.3 本身亦拒絕降級。
  → **區網 http 託管不可行**。
- **憑證必須是 bundle 內的公開 CA 且 hostname 相符**：下載走
  `.crt_bundle_attach = esp_crt_bundle_attach`（`ota.c:574`），建置
  `CONFIG_MBEDTLS_CERTIFICATE_BUNDLE_DEFAULT_CMN=y`（Mozilla common bundle）、
  `CONFIG_ESP_TLS_INSECURE` 未設定、無 skip-common-name。→ **區網自簽憑證不可行**
  （bundle 不含它，程式也沒有注入自訂 CA 的入口）。
- URL 長度 <1024 bytes 才走 BOOT 路徑（`ota.h`），超長退回同 session 下載（RAM 不足）；
  正常短網址沒問題。
- 圖像檢查在寫入前：板型/晶片不符 `REFUSED`；版本不比現行新且未 `force` 則
  `SKIPPED`（本專案各建置版本字串同為 `1.0.0+g799c86f2.dirty`，**測試時必須帶
  `force=true`**）；簽名在 `esp_ota_end` 驗（dev key），壞簽名 `FAILED`、舊槽不受影響。
- 下載逾時：30 秒無資料或 10 分鐘未完 → `FAILED`（`ota.h`）。

託管方案評估：

1. **Tailscale Funnel（建議）**：aipc 本機伺服器把 bin 放在公開 https 後面，
   憑證是 Let's Encrypt（bundle 內）、hostname 相符、URL 短、裝置經家用網路可達。
   兩種放法：`tailscale funnel <目錄>` 直接 serve 靜態檔，或
   `python3 -m http.server <port> --directory <目錄>` + `tailscale funnel <port>`。
   aipc 現況：Tailscale 1.104.2 在線，**Funnel 已在跑既有的 10000/8443 兩條分享
   （非本輪開啟）**，OTA 測試要新開一條分享——這是對外暴露新服務，**需要 Boss 點頭，
   本輪只評估、沒有開啟或改動任何 Funnel 設定**。
2. **公開靜態 https（GitHub Pages／物件儲存）**：技術上可行（真憑證 https），但我們的
   建置會公開可下載；簽名用的是公開 dev key，所以「洩漏」風險主要是未公開建置外流，
   仍建議 Boss 決定，不作預設。
3. 區網 http、自簽 https：如上，不可行（程式拒絕）。
4. Tailscale Serve（僅 tailnet 內）：裝置不在 tailnet，連不到，不行。

### 裝置最終狀態（本輪結束時）

- 韌體：`459bc90f…`（0001–0010），OTA 開、BOOT 開，宣告含
  `passport.wifi_status`＋`passport.ota`，閒置註冊 acked。
- 已存 Wi-Fi：本輪假網路測試加入的 `FIX7-NOSUCH-AP` 已用裝置端
  `>wifi.forget=FIX7-NOSUCH-AP` 清除；清單最終應僅剩 `CHT8506` 一組
  （Boss 可用下方操作卡第一行呼叫 `passport.wifi_status` 複核 `saved` 內容）。
- 配對：保留（開機 `setup=done`、`first: CHT8506`）。
- 未 commit（主 session 驗完 idle 與 patch 後 commit+push）；SDK 工作樹維持
  未提交狀態（0001–0010 皆在工作區），patch 檔在專案 `patches/`。

## 給 Boss 的在場測試操作卡（剩下的都要本人在場觸發）

### 1. 一句話查 Wi-Fi 狀態（隨時可做）

在與裝置的 Muse 對話裡說：「**請呼叫 `passport.wifi_status`**」。
預期：Muse 回包含 `connected`、目前 SSID/RSSI/頻道/IP、`saved` 已存清單
（SSID/auth/hidden/proxy 種類，永遠不含密碼）；裝置序列埠 log 出現
`passport hook: wifi_status connected=1` 一行。

### 2. OTA 六步觸發測試（韌體端已備好，差託管與觸發）

1. **建置測試版並留 SHA**：`scripts/build.sh`（本次的 `459bc90f…` 就是可測版本；
   之後每一版同理）。記下 bin 路徑與版本字串（現行字串
   `1.0.0+g799c86f2.dirty`，各版相同 → 第 3 步一定要 `force=true`）。
2. **USB 先刷該版並驗閒置**（若還沒刷）：`scripts/flash.sh`（內建備份複驗、不 erase）；
   序列埠看 `sent link.register (1716 bytes)`、`link.register acked`。
3. **託管＋觸發**：Boss 點頭後在 aipc 開 Funnel（新埠或目錄，見項3 建議 1），
   拿到 https 網址（如 `https://aipc-strix-halo.taild2b516.ts.net:<port>/muse-gadget.bin`）；
   在 Muse 對話請 Muse 呼叫 `passport.ota`，參數 `url=<該網址>`、`force=true`。
   預期先回 `result=restarting`（或 session 直接斷開重啟）：裝置 log 出現
   `passport hook: ota requested host=… force=1`、`passport hook: ota restarting: …`。
4. **看裝置在 OTA boot 下載並換槽**：重啟後開機先跑 OTA——log 依序可見
   `begin OTA (force=1, running=1.0.0+g799c86f2.dirty)`、`ota download` 的 GET、
   `incoming version=…`；下載完寫入另一槽並重啟進新 image，最後
   `sent link.register (1716 bytes)` + `link.register acked`。
5. **驗收＋壞簽名演練**：用 §1 的 `passport.wifi_status` 確認 SSID/清單還在、配對未遺失、
   兩條宣告都還在；再託管一顆「簽名被破壞」的 bin（任一字節翻轉即可，如
   `printf '\xff' | dd of=bad.bin bs=1 seek=4000000 conv=notrunc` 後改名託管），同樣
   `force=true` 呼叫一次——預期 `result=failed`（或開機 OTA 以 FAILED 結束後照常開機），
   裝置仍跑舊版並正常註冊 acked。BOOT 模式下載失敗的結果會報給「下一次」呼叫，
   所以壞簽名那次先看 log FAILED 與裝置照常上線即可。
6. **回滾演練**（選做）：建一顆開機即 crash 的 image（在 `app_run` 開頭加一行
   `abort();` 的臨時 patch 單獨建置，不進正式 patches），託管後以 `force=true` 觸發；
   新 image 無法在驗證窗內標記 valid（`PENDING_VERIFY`），bootloader 退回舊槽——
   等幾分鐘，預期 log 可見裝置回到舊版本字串並 `link.register acked`。
   測完用 USB 刷回正式版。

### 3. L3 實測（建議與 OTA 同場做）

1. 手機開熱點，給它一個 SSID（例如 `FIX7-PORTAL`）和密碼，**關掉熱點的行動數據/
   外網連通**（只允許裝置連上拿 IP，不通 Muse）；
2. 序列埠三行加入該熱點：`>wifi.ssid=FIX7-PORTAL`、`>wifi.pass=<密碼>`、`>wifi.connect`；
3. 等 ≥2 分鐘，預期 log 出現
   `Wi-Fi health: FIX7-PORTAL connected but Muse unresponsive for 120s; probing the next saved network`
   與 `Wi-Fi health: probing CHT8506 (excluded FIX7-PORTAL)`，最後回到 `CHT8506` 註冊 acked；
4. 用 §1 複核清單：`FIX7-PORTAL` 還在清單中但降到 `CHT8506` 之後（未刪除）；
   `>wifi.forget=FIX7-PORTAL` 可清除它。

## 不確定點

- L3 切換未實機觸發（見項1 缺口）；單網路場景下 L3 只會留下 log 與還原，不改變行為，
  但「唯一網路變成 captive portal 後到底能不能順利回到原網路」仍以 §4.3 實測為準。
- `passport.ota` 的 Muse 端實際呼叫回包、BOOT retained 行為、寫槽與回滾三段皆未實機
  （ §2.4 六步待 Boss 在場）；handler 與上游 product 擴充的官方範式同構。
- dev key 安全模型：任何人可簽出可被 OTA 接受的 image；單板自用可接受，
  之後多板要換 secret release key（hook-architecture §6.3）。
