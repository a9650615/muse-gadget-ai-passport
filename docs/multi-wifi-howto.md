# AI Passport 多 Wi-Fi 操作手冊（現行韌體）

研究日期：2026-12-11。範圍：用現行韌體加第二組網路、刪網路、自寫配對工具可行性。
方法：只讀碼審計（SDK 工作樹 `boss-desk/out/muse-recon-2026-12-10/gadget-check/muse-gadget-sdk`，
含本專案 patches 0001–0007）。本輪沒有對裝置連線寫入、沒有改韌體、沒有刷機。
行號以工作樹為準，`esp32/` 為前綴省略寫法。

## 結論摘要

1. **今天就能加第二組網路**，首選 USB 序列埠主控台三行指令（§2 路徑 A），
   不用手機、不用重新配對、不用清掉舊網路。
2. **手機 App 路徑加不了**：已配對的裝置拒絕新的配對 session（§1.2），
   開機 log 那行「long-press reset to pair again」按下去是**工廠重置、全部網路都刪**（§1.1），
   不是「再加一組」。
3. 排序：清單順序是「最近一次加入成功排第一」；開機實際挑選是先快取、再掃描訊號最強（§1.4）。
   8 組滿了淘汰**清單尾端**那組（最久沒成功加入的，§1.4）。
4. 自寫工具：只寫 Wi-Fi 的 companion 工具**可行且小**（§5.1）；
   完整仿手機 App 的配對工具**卡在 Boss 的 Meta 帳號 token**（§5.2），今天做不了完整版。

## 1. 重新配對路徑真相（行號證據）

### 1.1 長按 5 秒 = 工廠重置，會刪全部網路

- 觸發：實體鍵按住滿 **5000 ms**（`main/button.c:44` 的 `LONG_PRESS_MS`，
  `button.c:156-158` 到期觸發長按回呼；開機頭 3 秒的按壓不算）。
- 長按回呼走 `on_button_long_press`（`main/app.c:4558-4562`）→
  `reset_setup_from_control("button long-press", SETUP_RESET_FORGET_WIFI)`。
  作用域定義在 `app.c:952-963`：只有使用者在裝置上主動做的重置才刪 Wi-Fi，
  含「5 s hold、選單 Reset pairing、設定頁」。
- `SETUP_RESET_FORGET_WIFI` 對應 `config_clear_setup()`（`app.c:1022-1024`）→
  `begin_owner_reset(OWNER_RESET_FORGET_WIFI)`（`main/config_store.c:661-663`），
  刪全部 11 個 Wi-Fi key（`config_store.c:558-562` 的 `WIFI_KEYS`：`ssid`、`password`、
  `wifi_auth`、`wifi_channel`、`wifi_others`、`wifi_hidden`、`wifi_proxy`、`setup_wifi`、
  `wifi_trial`、`wifi_trial_f`、`wifi_trial_o`；`config_store.c:594-595` 執行刪除），
  外加 token pair、device key、passcode、臉、已綁定手機（`app.c:3013-3057`；
  `config_store.h:120-122`），驗證刪除後重啟回未配對狀態（`app.c:3454-3456`）。
- 同一條工廠重置路線還有：三鍵選單「Reset pairing」
  （`components/muse/muse_menu.c:135` 的 `ITEM_RESET`；`components/muse/muse_input.c:594`
  註解明說 "wipes pairing and Wi-Fi, then restarts"）與設定頁 Bluetooth 頁的
  「Reset pairing」按鈕（`components/muse/muse_settings_ui.c:1804-1805`，
  最終走 `muse_link_reset_setup` → `app_reset_setup_async`，
  `main/muse_glue.c:530-532`、`app.c:5005-5013`，同為 FORGET_WIFI）。
  `device.guide` 也這樣寫：「Settings > Reset pairing forgets Wi-Fi and the pairing」
  （`devices/guides/muse.md:53`）。
- 所以長按後重新配對 = **第一組網路重新開始**：舊清單已空，試用回滾沒有東西可滾
  （機制見 §1.3）。要在新網路上配對成功，手機需先在 App 開「Allow community devices」
  再 Add Device（流程見 `boss-desk/out/muse-recon-2026-12-10/REPORT-gadgets.md` §1.5）。

### 1.2 已配對時手機無法直接再配一次（AI Passport 不是 BLE gadget）

這是本輪最重要的修正。先前的 `docs/firmware-extensibility.md` §1.5/§1.8 寫
「已設定裝置可再走一次完整配對」，那是 **BLE gadget**（`CONFIG_MUSE_GADGET_BLE_AUDIO`）
的路徑。AI Passport 的建置沒有開這個旗標：

- 建置設定檔 `esp32/build-muse-ai-passport/sdkconfig` 有
  `# CONFIG_MUSE_GADGET_BLE_AUDIO is not set`（本輪直接讀建置產物核對）。
- 已配對（`config_setup_complete()`）且非 musegadgets 裝置時，`pairing_client_hello`
  直接回 `error_pairing_unavailable`，註解寫明「Re-pairing goes through unpair/reset,
  never a new session here」——只有 gadget 才走可再配的新 session
  （`main/ble_server.c:449-457`）。
- 廣告面同理：已設定且未開 companion 時不廣告設定服務（`ble_server.c:1253-1261`）；
  開機 log 的「BLE setup disabled; long-press reset to pair again」
  （`app.c:5892`）就是這條路的提示。`open_setup_window` 與 `enter_advertising_state`
  在已設定時都直接返回（`app.c:4494-4500`、`app.c:4085`）。
- 協定文件自己也這樣分：Gadget setup v2（可隨時重配、journal 備份舊設定）只適用
  BLE gadgets，「Wi-Fi Link firmware … aren't BLE gadgets and don't change」
  （`protocols/README.md:175-177`；重配規則 `protocols/README.md:236-256`）。
- companion 的加密 `unpair` 動作也救不了：它是 sensitive action，需要先有
  已確認的加密配對 session（`ble_server.c:395-404`、`ble_server.c:528-530`），
  而上面已證明已配對裝置的 hello 會被拒，session 建不起來。

**例外（保留 Wi-Fi 的解除配對）**：伺服器端解除配對走 KEEP_WIFI。
裝置收到 `node.unpaired` 後以 `SETUP_RESET_KEEP_WIFI` 重置並重啟
（`app.c:5140` 的 `ws_unpaired_task`），`config_unpair_owner` 不刪 Wi-Fi key
（`config_store.c:657-659`、`config_store.c:595` 只在 FORGET_WIFI 時刪）。
手機 App 的 Forget 若是走伺服器解除配對（App 原始碼不在審計範圍，屬【推論】），
之後再 Add Device 配新網路時，舊清單還在、會 append 且有回滾（§1.3）；
但這條路徑的 App 行為（Forget 會不會連伺服器紀錄一起刪、Devices 頁顯示什麼）
**未能驗證**，見 §4、§6。

### 1.3 配對新增一組：append + 試用 + 回滾（在 state 未配對、保 Wi-Fi 的前提下）

適用前提：裝置處於未配對狀態但 NVS 裡還留著舊網路（§1.2 的 KEEP_WIFI 解除配對後，
或 token 被伺服器撤銷時 `config_unpair()` 只清配對、保留 Wi-Fi，`app.c:1695-1709`）。
流程在 `on_provision`（`app.c:2526` 起），Wi-Fi 相關步驟：

1. **先真連線**：用手機給的 SSID/密碼（與種類）實際加入（`app.c:2659` 一帶
   `wifi_mgr_connect`，逾時 60 秒）。加入失敗回 `wifi_failed`，什麼都不存
   （`app.c:2660-2662`；種類/密碼不合規在存檔前就拒絕，`app.c:2646-2657`）。
2. **存檔 = append 且排第一**：加入成功先發 `wifi_connected`（`app.c:2670`），
   再 `save_setup_wifi`（`app.c:872-881`）：先快照舊清單、開啟試用
   （`wifi_known_trial_begin`，備份寫 NVS `wifi_trial*`），然後
   `wifi_known_remember` 把新網路放第一位、舊網路順序保留（`app.c:853-859`；
   `main/wifi_known.c:560-581` 的 `edit_remember`）。
3. **試用期判準（兩段）**：
   - AI Passport 是 Link 建置（非 gadget），配對會在 commit 前先在新網路上連 VM：
     `check_vm` 在非 gadget 路徑恆為真（`app.c:2748-2749` 的 `#else bool check_vm = true`）；
     Muse 完全沒回應（captive portal）→ `wifi_failed` + `muse_unreachable`
     （`app.c:2763-2771`），走 `done:` 把清單還原（`app.c:2843` 的
     `put_back_setup_wifi` + `give_back_trial`，`app.c:894-910`）。
     有回應 → commit 時結束試用（`commit_setup_wifi`，`app.c:888-891`）。
   - 若 commit 時沒驗到 VM（gadget 路徑/斷電邊界），試用在 heartbeat 續判：
     `wifi_trial_tick`（`app.c:4630-4670`）——Muse 有回應（VM session 在跑或 API 在加入後回過）
     就保留（`app.c:4655-4658`）；加入滿 **120 秒**（`WIFI_TRIAL_US`，`app.c:4619`）沒回應、
     或設定根本沒完成，就 `wifi_known_trial_revert()` 還原成配對前快照並斷線
     （`app.c:4663-4670`）。試用備份在 NVS，斷電不怕，下次開機 heartbeat 續判。
4. **後段失敗也還原**：token/`device_key`/端點任一步失敗都走 `done:` 還原清單
   （`app.c:2843`）。已配對裝置的舊網路在失敗後由 keeper 重新加入
   （`app.c:2847-2852`；gadget 專屬的 journal 路徑 `app.c:2586-2594` 在本建置不編入）。
5. 人工改網路會結束試用（`app_wifi_set_credentials` 結尾 `wifi_known_trial_end`，
   `app.c:4711-4713`；`wifi_known_forget` 同理，`wifi_known.c:589-605` 的
   `edit_forget` 回傳結束試用）——手動改的東西 revert 永遠蓋不掉，這是刻意設計。

### 1.4 排序與淘汰規則（回答：最近成功第一，還是訊號最強第一）

兩層語意並存（`docs/firmware-extensibility.md` §1.2 已盤點，本輪複核關鍵行）：

- **清單順序 = 最近一次加入成功優先**。每次成功加入，`join_saved_network` 把該組搬到
  第一位（keeper 側註解亦明寫 "Joining a network moves it first"，`main/muse_glue.c:816-817`）；
  上限 8 組（`main/wifi_known.h:37` 的 `WIFI_KNOWN_MAX 8`）。這只是探測順序與 tie-breaker。
- **實際挑選順序 = 掃描結果訊號最強先試**（JOIN_ANY 主迴圈，
  `docs/firmware-extensibility.md` §1.2 引 `app.c:751-798`，本輪讀到 `app.c:690-730` 的
  JOIN_FIRST/快取段）：快取 AP 直連 → 第一組的 channel 探測 → 全頻道掃描依 RSSI 由強到弱試
  （一輪上限 `WIFI_JOIN_TRIES = 3` 組）→ 隱藏網路殿後。所以家裡與辦公室同時在範圍內時，
  用的是**當下訊號較強**的那組，與清單順序無關；手動在設定頁/主控台選的網路走
  JOIN_FIRST 只試該組（`app.c:701-707`）。
- **淘汰 = 清單尾端**（最久沒有成功加入的那組，不是「最久沒被掃到」這種時間戳淘汰——
  資料結構裡沒有時間戳）。`edit_remember` 新網路放第 0 位，其餘依序 append，
  `append` 在 `count >= WIFI_KNOWN_MAX` 時直接丟棄（`wifi_known.c:117`），
  所以第 9 組進來時被丟的是原本的第 8 組。keeper 的鏡像清單同規則
  （`muse_glue.c:322-323`：「moving it up or pushing out the oldest」）。
  另有 NVS JSON 總長 4000 bytes 上限，超限時同樣從最舊開始丟（`wifi_known.c:51`、
  `wifi_known.c:348-374`，見擴充性研究 §1.1）。

## 2. 今天就能做的加網路步驟

三條路徑底層是同一條：`muse_settings_set_wifi` → keeper `op_wifi_set`
（`main/muse_glue.c:303-340`）→ 存入 NVS 清單（`app_wifi_set_credentials`，
`app.c:4692-4714`，append 並結束試用）→ keeper 以 JOIN_FIRST 加入該組
（`muse_glue.c:794-810`；`app.c:701-707`）。差別只在輸入介面。
**重要差異提醒**：手動路徑是「先存、再加入」，沒有配對路徑的試用回滾——
密碼打錯或遇到 captive portal 時，新網路還是會留在清單第一位，靠後續
JOIN_ANY 的 RSSI 排序與重試收拾（§2.4 失敗表）。

### 路徑 A（推薦）：USB 序列埠主控台三行指令

裝置有兩條 USB 通道：log 走 USB-Serial-JTAG（板定義見
`devices/sdkconfig.muse-ai-passport` 的 `CONFIG_ESP_CONSOLE_USB_SERIAL_JTAG=y`，
UART0 因為背光腳位不用）。主控台輸入由 `muse_input` 的 serial task 處理：
`>` 開頭的行送進 `muse_ble_command(line, MUSE_LINE_WIRED)`
（`components/muse/muse_input.c:3227-3235`）。wired 來源不需要 Phone setup
視窗、也不需要 BLE 綁定（`components/muse/muse_ble.c:236-260` 的 gate 只管 wireless；
註解 `muse_ble.c:224-226`：「the USB console is fully open」）。

步驟（在 aipc 上，用既有抓 log 的序列埠工具連線，行尾 `\n`）：

```text
>wifi.ssid=<新網路 SSID>
>wifi.pass=<密碼>        （開放網路整行省略；SSID 有 `=` 或空白時此行格式不適用）
>wifi.connect
```

- 三行要連續送、中間不要混其他指令：pending 憑證只活在當下這組連線/來源，
  任何其他指令或來源切換都會把沒送完的 pending 丟掉
  （`muse_ble.c:180-181`、`muse_ble.c:368-400` 的 `run_line`）。
- `wifi.connect` 的處理（`muse_ble.c:268-276`）：打開 Wi-Fi、把 SSID/密碼送進
  `muse_settings_set_wifi`，然後清掉 pending（送出的一定是完整一組，不會半套）。
- 預期 log：keeper 印 `joining <SSID>`（`muse_glue.c:809-810`），成功後走
  正常連線路徑（畫面顯示已連線、SSID 變成新網路）。
- 開放/OWE 網路：`wifi.pass` 省略即空密碼；種類由掃描結果判定
  （`app.c:4704-4708`）。有密碼的網路一律按 PSK（除非該組之前存過 SAE）。

> 為什麼確定這條在 AI Passport 建置活著：Muse 建置下 sdk_token 自己的
> UART/USJ reader 不啟動（`app.c:5620-5623` 的 `#if ... && !CONFIG_MUSE_ENABLED`），
> `>sdk_token=` 改由 muse_input 的主控台經 glue hook 分派
> （`muse_glue.c:1151`），所以 muse_input 的 serial task 是 USB 輸入的唯一讀者。
> 但「實際送三行後裝置是否加入成功」仍屬【未驗證：需實機】（§6 第 1 項）。

### 路徑 B：BLE companion（官方 `ble_setup.html`，不經過手機 App）

韌體 companion 服務（`components/muse/muse_ble.c`）就是同一套 `wifi.*` 行指令，
改走 BLE。官方有現成參考客戶端 `esp32/tools/muse/ble_setup.html`
（Web Bluetooth，Chrome；服務/特徵 UUID 在該檔 `ble_setup.html:120-122`，
連線步驟在檔頭 1–3 點、`ble_setup.html:257-300`）。

步驟：

1. 裝置上開 Phone setup：三鍵選單的「Phone setup」項（`muse_menu.c:121`、
   `muse_menu.c:593` 切換）或 AUX 鍵雙擊切換（`muse_input.c:501` 的
   `toggle_phone_setup`）。開啟後有 **10 分鐘視窗**
   （`muse_ble.c:140-155` 的 `muse_ble_open_setup_window`，log 會印
   "phone setup: Wi-Fi and account writes open for 10 min"）。
   已配對時 wireless 寫入必須在視窗內（`muse_ble.c:256-261` 的 gate），
   視窗外回 `error: locked: use Phone setup or reset pairing`。
2. 瀏覽器開 `ble_setup.html`（`cd tools/muse && python3 -m http.server 8000`），
   Connect 選 `MuseGadget-…`，BLE 配對跳出的 6 位數字碼畫面上有顯示，
   照著輸入（LE Secure Connections passkey，官方頁面步驟 3）。
3. 填新網路 SSID/密碼，按加網路的按鈕；頁面依序送 `wifi.ssid` → `wifi.pass` →
   `wifi.connect`（`ble_setup.html:340-343`），結果看頁面 log（status 特徵通知，
   例 `ok` / `error: …`）。
4. 用完把 Phone setup 關掉。注意：已配對裝置**開機時 keeper 會強制把 Phone setup
   關掉**（`muse_glue.c:714-719`「registered; phone setup BLE off at boot」），
   所以每次要用都要在當次開機內手動開。

密碼保密性：`wifi.pass` 走配對後的加密 BLE 連線（先綁定 passkey 才放行寫入，
`muse_ble.c:224-226` 註解 "already needs the passkey bond"）。被動旁聽拿不到明文；
主動 MITM 只可能在第一次配對當下（無證明機制，見 §5.2 安全性），
所以要在本人看著裝置、視窗時間內完成。

### 路徑 C：裝置設定頁（程式存在，AI Passport 實機入口未驗證）

完整設定頁的 Wi-Fi 頁（`components/muse/muse_settings_ui.c:1565-1590`）有：
Wi-Fi 開關、已存網路清單、「Scan for networks」按鈕、「Other network…」手動輸入。
掃描列表點一個網路（`muse_settings_ui.c:1345-1355` 的 `on_wifi_ap`）就直接加入
（有密碼的跳密碼輸入框）；或「Other network…」打 SSID 再打密碼
（`muse_settings_ui.c:1357-1368`）。這條路在程式上是通的（同路徑 A 的底層），
但 AI Passport 無觸控（三鍵：OK=talk、DOWN=aux 開選單、UP=up，
`components/muse/boards/board_ai_passport.c:415-427` 的 `key_edges`），
**在實機上如何翻到設定頁、螢幕鍵盤打密碼的體驗未驗證**（擴充性研究 §1.6、
§不確定點 2），列入 §6。

三鍵選單本身（`components/muse/muse_menu.c`）只有 Wi-Fi 開/關
（`muse_menu.c:595-597`），**沒有網路清單、切換、忘記單組入口**——勿在選單找。

### 2.4 失敗時裝置狀態與回到可用狀態（路徑 A/B/C 共通底層）

| 情景 | 裝置狀態 | 如何回到可用 |
|---|---|---|
| 密碼打錯（加入被拒） | 新網路已存進清單排第一（先存後連）；JOIN_FIRST 失敗後 keeper 退避重試，之後 JOIN_ANY 依 RSSI 挑範圍內其他組（`muse_glue.c:811-843`）。錯誤條目不影響其他組連線，但新網路若訊號最強，每輪會先試它一次（上限 3 組/輪） | 用正確密碼重送一次 A 的三行（同 SSID 會覆寫密碼並搬回第一，`wifi_known.c:560-581`）；或 `>wifi.forget=<SSID>`（§3）刪掉。按 talk 鍵/喚醒畫面可立刻重試不等退避（`muse_glue.c:278-280`） |
| 連得上但不能用（captive portal/無外網） | Wi-Fi 與 IP 都通，keeper 認為已連線不會換網路；VM 連不上只在同一個網路上重試（此缺口見擴充性研究 §1.3、§2.1）。**手動路徑沒有試用回滾** | 手動切回：對舊網路重送 A 的三行（舊組還在清單第 2 位），或刪掉新組（§3）。不要等它自動換，它不會換 |
| SSID 不在範圍內 | JOIN_FIRST 失敗→`APP_WIFI_NOT_NEARBY` 退避（`muse_glue.c:823-832`），之後 JOIN_ANY 連回範圍內的舊組 | 走到新網路範圍內即可；或先刪掉（§3） |
| 送一半斷線（pending 被丟） | 什麼都沒存（pending 只在 RAM，`muse_ble.c:182-187`） | 重送三行 |
| 8 組滿了再加 | 最舊（尾端）那組被淘汰，無提示 | 無法復原，只能重加；家裡/辦公室常用組因為「最近成功排第一」通常不在尾端 |

## 3. 刪單組、清全部、工廠重置（操作與風險）

| 操作 | 做法 | 影響範圍 | 風險與還原 |
|---|---|---|---|
| 忘記單組 | 序列埠 `>wifi.forget=<SSID>`（`muse_ble.c:276-280`「just that one」）；BLE companion 同指令；設定頁在已存清單點該組兩下（4 秒內第二次點擊，`muse_settings_ui.c:1372-1383` 註解 "Two taps within a few seconds forget"；Wi-Fi 頁說明文字 `muse_settings_ui.c:1589`） | 只刪該組（含其 proxy 設定）；若刪的正是使用中網路，keeper 先斷線再由 JOIN_ANY 連其他組（`muse_glue.c:637-646`） | 低。刪錯只能重打密碼重加。8 組上限下屬日常操作 |
| 清空全部網路（保留配對） | 序列埠 `>wifi.forget=`（空值，`muse_ble.c:280-281` → `muse_settings_set_wifi("", "")`，keeper 清空鏡像 `muse_glue.c:312-313`，最終 `wifi_known_forget_all`，`app.c:4694-4697`、`wifi_known.c:609-618`）；設定頁同效 | 只清 Wi-Fi 清單，token/配對/VM 綁定保留；裝置離線直到再加網路（離線時仍可開機、開選單） | 低。還原＝重加網路；不需要手機重配 |
| 工廠重置（清全部＋解除配對） | 長按 5 秒（§1.1）、選單 Reset pairing、設定頁 Reset pairing | Wi-Fi 11 個 key 全刪 + token pair + device key + passcode/臉/綁定手機，全清（`config_store.c:594-602`、`app.c:3013-3057`） | **高**：之後必須用手機 App 完整重配才能用（含 token 重新簽發）。手機不在身邊就等於裝置不能用。不要拿長按當「加網路」手段 |
| 保留 Wi-Fi 的解除配對 | 伺服器 `node.unpaired`（App Forget【推論】，`app.c:5140`）或 token 被撤銷（`app.c:1695-1709`，重啟回未配對但 Wi-Fi 還在） | token/K/設定標記清除，Wi-Fi 8 組保留；重啟後廣告配對服務 | 中：重配連結回來前裝置離線；重配時新網路 append（§1.3），失敗回滾舊清單 |

補充：主控台另有 `>wifi_proxy=`（`main/sdk_token_console.c:63-100`），只能替**已存**的網路設/清 proxy，不能加網路。沒有 `>wifi` 加網路/忘記以外的憑證指令；`>sdk_token=` 是換 SDK token，與配對狀態無關（換了要重配才生效，見擴充性研究 §3.1）。

## 4. 手機 App 側：能從韌體推論什麼、不能推論什麼

App 原始碼（Android/iOS）不在本次審計範圍，`REPORT-gadgets.md` §1.5 只記錄了
既有操作流程（開 Allow community devices → Add Device → 按鍵確認 → provision_v2）。
以下分開標示【韌體證實】與【App 未知】。

**韌體證實（不論 App 怎麼寫，裝置行為如此）：**

- 已配對的 AI Passport 拒絕新配對 session（§1.2，`ble_server.c:449-457`）。
  所以 App 就算有「同一台再配一次」按鈕，裝置也會回 `error_pairing_unavailable`
  （明文 status，`ble_server.c:456`）。App 若要再配，必須先讓裝置回未配對狀態
  （伺服器解除配對，或裝置端重置）。
- 配對狀態回報流是加密 `pairing_status` 訊息，順序固定：
  `confirm_required`（`app.c:4288`）→ 按鍵後 `pairing_confirmed`（附帶 `sdk_token`，
  `main/link_pairing.c:1194-1201`；發送點 `app.c:4203-4209`）→
  `wifi_connecting`（`app.c:2624`）→ `wifi_connected`（`app.c:2670`）→
  `auth_ok`（`app.c:2803`）。失敗回 `wifi_failed` 並可附 `reason`
  （`not_found`/`wrong_password`/`unsupported_security`/`no_ip`/`timeout`/
  `muse_unreachable`，`protocols/README.md:116-133`；`muse_unreachable` 在本建置由
  commit 前 VM 檢查判定，`app.c:2763-2771`）。逾時類回 `pairing_confirm_timeout`
  （`app.c:4107`、`app.c:4129`）。
- `wifi_connected` 只代表「裝置已加入該網路」，不代表新網路會被保留：
  commit 前檢查失敗或後段失敗時清單還原（§1.3）；App 沒收到 `auth_ok` 前不可假設成功。
- App 一次 `provision_v2` 只帶一組 SSID（`ble_server.c:586-606` 解析；
  `protocols/README.md:107`「A setup that fails puts the saved networks back」）。
- Devices 頁顯示範圍：韌體註冊 `device_family: "gadget"` 與 `model_id`
  （`protocols/README.md:204-216`，`REPORT-gadgets.md` §1.4 已盤點），
  但韌體從不回報已存 Wi-Fi 清單給 App（`link.register` 無此欄位；
  `device.health` 只有電量與連線事件，擴充性研究 §3.2）。
  App 的 Devices 頁有沒有網路資訊，韌體上無證據支持 — 視為【App 未知，傾向沒有】。

**App 未知（需要 Boss 實機確認，見 §6）：**

- App 有沒有「不解除配對、只加一組網路」的入口（韌體 companion 有此能力，§2 路徑 B，
  但那是給 `ble_setup.html` 的舊 companion 服務；手機 App 是否驅動它未知）。
- App 的 Forget 是刪伺服器 node 紀錄、還是只在本地藏起來；Forget 之後 Add Device
  是否產生同一個 node 還是新 node。
- 已配對裝置在 App 列表中點進去有沒有網路/重新配對選項。

## 5. 自寫配對工具可行性（設計級，不實作）

分兩層：Tier 1 只寫 Wi-Fi（companion 協定），Tier 2 完整仿配對。
結論：**Tier 1 可行、建議做；Tier 2 加密鏈可複製，但卡帳號 token，今天建議不做。**

### 5.1 Tier 1：companion Wi-Fi 工具（可行）

目標：aipc 上一個小 Python 工具，掃 BLE 找到 AI Passport、配對、送三行 `wifi.*`，
不需要 Meta 帳號、不需要 token、不經過手機 App。協定本體就是 §2 路徑 B 的那套文字指令。

契約（全部在 SDK 現成檔案）：

- 服務 UUID `4d757365-0001-4000-8000-6a6f6c6c7900`，CMD 特徵 `…0002…`，
  STATUS 特徵 `…0003…`（通知回 `ok`/`error: …`，`ble_setup.html:120-122`、
  `ble_setup.html:340-347` 為官方參考客戶端）。
- 指令集：`wifi.ssid=`、`wifi.pass=`、`wifi.connect`、`wifi.forget=`（`muse_ble.c:262-281`）。
- 寫入前置：裝置端 Phone setup 開著且在 10 分鐘視窗內（§2 路徑 B 步驟 1；
  視窗外回 `error: locked`，`muse_ble.c:256-261`）、BLE 已綁定（passkey）。
- 加密：靠 BLE LE Secure Connections 的 LTK（配對當下用裝置畫面上 6 位碼）。
  `wifi.pass` 在加密連線建立後才送；被動旁聽安全，第一次配對瞬間若有主動 MITM
  且無人看畫面驗碼才有風險 — 與任何 BLE 配對同級，但要誠實標示：
  此協定沒有裝置證明（見 §5.2 的 community auth 通則）。

模組拆解（aipc、BlueZ/dbus 或 bleak）：

1. `scan`：BLE scan 找 `MuseGadget-*` 名稱（或 companion 服務 UUID），印 RSSI/位址。
2. `pair`：BlueZ Agent 註冊 passkey entry（畫面 6 位碼由 Boss 口頭/看畫面輸入工具，
   或讓工具印出等待輸入）；配對失敗重試上限、逾時自動斷線。
3. `send`：連 companion service，依序寫三行（每行等 status 回覆再送下一行；
   中間不插其他指令——pending 會被其他指令清掉，`muse_ble.c:248-251`）；
   `wifi.forget=<ssid>` 為刪單組模式。
4. `verify`：送完後等裝置 log/狀態確認加入（工具讀不到裝置只回的 `ok`，
   需與畫面或序列埠 log 對照，或送完後由 Boss 問裝置一句話驗證 VM 通）。

風險與還原：誤寫 SSID/密碼只會留下錯條目（§2.4），`wifi.forget` 可刪，
**不會弄壞配對狀態**（這條協定碰不到 token）。最大操作風險是 10 分鐘視窗太短導致
中途被鎖（回 `error: locked`，重開 Phone setup 即可）、以及把錯誤密碼留在第一位
（JOIN_ANY 仍能連舊組，只是多試一次）。Tier 1 不需要碰 §5.2 的任何東西，今天就能寫。

### 5.2 Tier 2：完整 Link 配對工具（加密可複製，卡在帳號 token）

目標：仿手機 App 完整走 `pairing_client_hello` → 按鍵確認 → `provision_v2`（含新網路 + token pair）。
分三段看：傳輸加密（可複製）、按鍵確認（需人）、token 簽發（**卡點**）。

**（一）Community pairing v5 加密鏈 — 規格完整、可複製**

- 版本 5、community 模式 `pairing_auth: "none"`（`main/pairing_transcript.h:22-29`）：
  裝置不附廠商 ECDSA 簽名（`link_pairing.c:932-941` 只在非 community 才要求
  `device_proof`），工具端不需要任何廠商金鑰。代價是協定自承「不驗證 ECDH 對端、
  防不了主動 MITM」（`linux/src/musegadget/pairing.py:17-24` 函式 docstring；
  `protocols/README.md:340-355` Security 節同義）。
- 流程：hello（手機 ephemeral P-256 公鑰 + 16B nonce，`link_pairing.c:828-859`）→
  裝置回 `pairing_ready`（device_pub、device_nonce、transcript_hash、session_id，
  `link_pairing.c:949-965`）→ 加密 `pairing_client_finished` →
  `confirm_required` → **實體按鍵**（Link 建置要 60 秒窗內按，`pairing_transcript.h:29`
  `PAIRING_CONFIRM_TIMEOUT_SECONDS 60`；按壓開始於提示前不算，`link_pairing.c:66-77` 附近邏輯）→
  `pairing_confirmed`（帶 `sdk_token`，`link_pairing.c:1194-1201`）→
  加密 `provision_v2` → `wifi_connecting`/`wifi_connected`/`auth_ok` 或 `wifi_failed`。
- 金鑰調度（裝置端實作，工具端鏡像）：ECDH P-256 共享秘密 X 座標
  （`link_pairing.c:684-700`）→ salt = SHA256(mobile_nonce‖device_nonce‖transcript_hash)
  （`link_pairing.c:705-709`）→ HKDF(master=ECDH, salt, info=`hatch-link ble setup v1`)
  分 `mobile->device`/`device->mobile` 兩把 AES-256-GCM key
  （`link_pairing.c:712-721`；label 定義 `link_pairing.c:64`）。
  session_id = SHA256(`hatch-link session id v1`‖transcript_hash‖ECDH)[0:16]
  （`link_pairing.c:724-736`）。record 格式：`pairing_encrypted` JSON
  （session_id/counter 十進位字串/ciphertext/tag，base64url，`link_pairing.c:672-679`），
  GCM nonce = label hash 前 4B ‖ 方向 1B ‖ counter u64 BE（`link_pairing.c:601-626`），
  counter 嚴格遞增、重複即拒（`link_pairing.c:985-1000` 附近 `decrypt_command`）。
- transcript 字串格式逐行定義在 `main/pairing_transcript.c:25-61`
  （`hatch-link-pairing-v5\nversion=5\ninitiator_role=mobile\n…`，含
  device_id/node_id/mac/firmware_version/auth/epoch/policy/confirm_timeout 與雙方 pub/nonce）。
- 參考實作：Linux SDK 有完整 Python 裝置端（`linux/src/musegadget/pairing.py`，
  用 `cryptography`：ECDH/HKDF/AESGCM，函式 docstring `pairing.py:17-24`），
  工具端是同一套數學的鏡像（自己產生 ephemeral、算同一組 key），
  另有官方測試向量 `esp32/tests/vectors/link_pairing_v5.json`
  （`protocols/README.md:51-53` 指向；逐位元對照驗證用）。
- `provision_v2` 欄位：`ssid`/`password`/`auth`（選填，缺則裝置自判）、
  `access_token`/`refresh_token`/`token_type:"device"`（**必填**，見下一段）、
  `username`（選填）、`api_url`/`api_url_v2`/`noise_host`（選填，缺用預設 `api.muse.ai`；
  有給必須在伺服器白名單否則 `error_invalid_host`，`ble_server.c:608-610`）、
  `preferred_vm_id`（選填，缺則用帳號預設 VM，`protocols/README.md:150-162`）、
  `proxy`（選填）、`device_key`/`device_key_id`/`vm_kind`（選填；本建置
  `CONFIG_HOMEHUB_DEVICE_KEY_AUTH is not set`，帶了也被忽略，`ble_server.c:623-636`）。

**（二）Device token pair 從哪來 — 這是卡點**

- 韌體驗證：`provision_v2` 必須帶 `access_token` + `refresh_token` 皆非空且
  `token_type == "device"`，否則 `error_missing_credentials`（`ble_server.c:587-606`）。
- 簽發端點在韌體裡寫死：`POST https://api.muse.ai/device_token/mint`
  （`main/vm_api.c:43`；預設 base URL `main/vm_api.h:28`），
  body `{"device_id": <node_id>, "sdk_token": <mgst_...>}`，
  header `Authorization: Bearer <帳號 access token>`（`vm_api.c:441-450`、`vm_api.c:629-645`）。
- SDK token 的角色：`pairing_confirmed` 從裝置帶給客戶端（`link_pairing.c:1194-1201`），
  客戶端拿它放進 mint body（上行）。aipc 有 SDK token（`~/.config/muse-gadget/sdk_token`，
  本專案 README 安全節）— 這半邊工具自己有。
- **帳號 access token 的角色：mint 的 Bearer。** 正常路徑是手機 App 用 Boss 的
  Meta 登入 session 完成這次 mint（或送進來的就是即將過期的帳號 token 再由韌體 mint，
  `app.c:1760-1775` 的 `accept_pairing_credentials` mint 分支）。
  aipc 上沒有 Boss 的帳號 session，手機 App 的 session 也沒有官方匯出管道。
  沒有這顆 token，mint 必回 401/403，`provision_v2` 只能走到 `auth_failed`。
  偷渡/逆向手機 session 不在本研究的授權範圍，也不是可靠工程路線（token 壽命、綁定、風控未知）。

**（三）Code proof / device key 證明**

- Community 模式沒有 code proof、沒有裝置簽名（`pairing_auth: "none"`，
  `pairing_transcript.h:28`；只有 fleet 單位才附 eFuse ECDSA `device_proof`，
  `link_pairing.c:552-560`、`link_pairing.c:932-941`）。工具端對 AI Passport 不需要任何證明材料，
  要證明的只有「按鍵的人在場」（實體按鍵，無法軟體代按；release 建置
  `>pair.confirm` 主控台代按只在 bench/test 建置，`protocols/README.md:330-341`，
  本建置 `CONFIG_MUSE_BENCH_IMAGE is not set`）。
- Device key（選配的 VM 綁定）證明在 `device_key`/`device_key_id`/`vm_kind` 三欄位組
  （`protocols/README.md:163-166`），本建置關閉此功能（上行 sdkconfig 關閉），工具省略即可。
- Token proof key K：只在 gadget 路徑由韌體在 commit 時從 access token 派生
  （`gadget_commit_prepare`，`app.c:1447-1459`，整段在 `CONFIG_MUSE_GADGET_BLE_AUDIO` 內；
  存放 key 名 `mg_proof_k`，`config_store.c:502`），客戶端（App）同理自派生
  （`protocols/README.md:140-141`）。AI Passport 建置此段不編入，Link commit
  （`complete_setup_and_stop_ble`，`app.c:2810-2843` 一帶）不寫 K。Provisioner
  送完 pair 後不需要保管 K（AI Passport 非 musegadgets 裝置，之後也沒有 proof 連線要它）；
  若日後 Boss 要工具同時做 musegadgets 客戶端，再另行派生。

**（四）模組拆解與風險（Tier 2，真要做的時候）**

1. `mint`（← 卡點）：Boss 帳號 access token 取得方式先定案，否則整支不成立；
   取得後 `POST /device_token/mint`（body 如上），token 只進記憶體、寫入 0600 檔、用後抹除。
2. `ble`：BlueZ GATT 連設定服務 `7fdd3d1c-38ea-46cf-8b46-314ecf5f240c`
   （RX `4d593029-…`、TX `d75dc4ca-…`，`protocols/README.md:48-53`），chunk framing 照
   `ble_server.c` 既有；MTU 協商後分段。
3. `crypto`：ephemeral P-256、transcript 組字（照 `pairing_transcript.c:25-61` 逐字）、
   HKDF/GCM（照上行行號）；先用 `link_pairing_v5.json` 向量驗到逐位元一致再碰裝置。
4. `flow`：hello → pairing_ready → client_finished → 等 Boss 按裝置實體鍵（60 秒窗）→
   pairing_confirmed 取 sdk_token → mint → provision_v2 → 等 auth_ok/wifi_failed。
5. `verify`：auth_failed/token 問題與 wifi_failed 分開呈現（status + reason）。

還原路徑（實作錯誤把裝置配壞時）：配對失敗**不會**清掉舊設定——新 token 在 commit 前不落地，
清單有快照回滾（§1.3），舊 token/K 保留（非 gadget 的 Link 路徑由
`complete_setup_and_stop_ble` 只在成功時打標記，`app.c:2810-2843`；
gadget 的 journal 規則見 `protocols/README.md:245-249`）。
最壞情況（裝置進奇怪狀態）也有實體脫困：長按 5 秒必回配對廣告（§1.1，approval-free，
不需要任何憑證），代價是工廠重置後要用手機 App 重配（§3 風險列）。
Wi-Fi 密碼在 Tier 2 走 ECDH+HKDF+AES-GCM 加密 record，不是明文 BLE；
但 community 模式無對端證明，首次配對仍有 MITM 窗口（`pairing.py:17-24` 自承），
所以首次配對要在可信環境 + 本人按鍵，這是協定原罪、不是實作問題。

### 5.3 建議

- 先做 Tier 1（半天量級，它其實就是 `ble_setup.html` 的 Python 版）；
  日常「多加一組網路」Tier 1 完全覆蓋，且不碰帳號憑證。
- Tier 2 等 Boss 對「帳號 token 怎麼合法上 aipc」有定案再議；在那之前
  Tier 2 的 BLE 傳輸層寫好也送不出有效的 provision_v2。

## 6. 未驗證項清單（需要 Boss 實機配合）

以下每一項本輪都沒有實測（依分工：不對裝置連線寫入）；標明需要 Boss 在場的動作。

1. **路徑 A 序列埠三行實送**：USB 連線後送 `>wifi.ssid=`/`>wifi.pass=`/`>wifi.connect`，
   確認 log 出現 `joining <SSID>` 且畫面顯示已連線。另確認並行讀者的疑慮已由讀碼排除
   （§2 路徑 A 註，`app.c:5620-5623`），實送一次即可封案。
2. **路徑 B companion 實走**：裝置上開 Phone setup（選單項或 AUX 雙擊）、Chrome 開
   `ble_setup.html`、輸入畫面 6 位碼、送一組測試網路，確認視窗 10 分鐘與鎖定訊息行為。
   此為 Tier 1 工具的前置驗證。
3. **路徑 C 設定頁實機入口**：無觸控板上如何翻到設定頁 Wi-Fi 頁、掃描列表點選與
   螢幕鍵盤打密碼是否好用（§2 路徑 C）。
4. **雙網路實機行為**：家裡 + 第二組（例如手機熱點）同時在範圍時是否依 RSSI 挑選、
   離開第一組範圍後是否自動換到第二組（keeper 換組時序，擴充性研究 §不確定點 1）。
5. **captive portal 場景**：第二組給 DHCP 但不通外網時，確認手動路徑無自動回滾
   （讀碼結論 §2.4），且 `>wifi.forget=<SSID>` 能手動切回舊組。
6. **手機 App 路徑**：App 的 Forget 是否觸發伺服器解除配對（裝置應走 KEEP_WIFI 重啟，
   §1.2），Forget 後 Add Device 重新配對時舊網路是否真的 append 保留（§1.3）；
   App 是否另有「只加網路」入口或 Devices 頁網路資訊（§4 未知項）。
7. **Tier 2 向量驗證**（不碰裝置也可做）：`link_pairing_v5.json` 逐位元對照 Python 客戶端
   原型，在寫任何真連線程式碼之前先完成。
8. **aipc 藍牙可用性**：控制器存在已唯讀確認（`hci0` 在 `/sys/class/bluetooth/`、
   `bluetoothctl list` 回 default controller）；Tier 1 開工前的唯讀掃描
   （找 `MuseGadget-*` 是否被看見）未做，屬不連線操作，可隨時補。
