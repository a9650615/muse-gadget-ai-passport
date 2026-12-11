# Muse Gadget（AI Passport 版）韌體擴充性研究

研究日期：2026-12-11。範圍：多 Wi-Fi 支援現況審計＋最小設計提案＋擴充面盤點。
方法：只讀碼審計，沒有改韌體、沒有建置、沒有刷機。

審計基準：

- 上游 `facebookincubator/muse-gadget-sdk` 鎖定 commit `799c86f`，工作樹是
  `boss-desk/out/muse-recon-2026-12-10/gadget-check/muse-gadget-sdk`，已套用本專案 patches 0001–0007。
- patches 0001–0007 只動 `main/noise_control.cpp`、`components/muse/muse_audio.c`、
  `components/muse/muse_chat_link.c`（`git status` 已核對），不碰 Wi-Fi 相關檔案，
  所以本文所有 Wi-Fi 行號即上游 799c86f 的行號。
- 行號都指工作樹路徑，`esp32/` 為前綴省略寫法之基準（例如 `main/app.c:173`）。
- 實機 log 證據在 `boss-desk/out/muse-recon-2026-12-10/gadget-flash/debug-20261211/`：
  `serial5` 有 `found provisioned creds in NVS, reconnecting (first: CHT8506)`；
  `serial8` 有 `muse_settings: vol 70, mic 30 dB, bright 25, sleep 120s, wifi on (network saved by Link), ble off`。
- 記憶體基準（開機值）：`serial8` heap free 49660／largest 43008；`serial12` 52216／45056；
  `muse: ready` 後 free 約 35K；一回合中 largest8 約 10240（serial12 的 turn heap 行）。
  本板無 PSRAM，一切設計先算這筆帳。

## 第一部分：多 Wi-Fi 現況審計

結論先講：**主體已經支援多 Wi-Fi——存 8 組、依訊號挑、斷線自動換下一組、配對新增自動附帶舊組、
試用失敗自動退回——缺的只有兩處：「連得上但不能用」時不會換網路、「連線中」不會主動漫遊換網路。**
判定是「部分支援、需小改」，不需要新機制。逐項證據如下。

### 1.1 已存網路的資料結構

儲存層在 `main/wifi_known.c` 與 `main/wifi_known.h`，上層邏輯在 `main/app.c` 的
`join_saved_networks()`，底層連線在 `main/wifi_mgr.c`。

- 上限 **8 組**：`wifi_known.h:37` 的 `WIFI_KNOWN_MAX 8`；SSSID 上限 32 bytes、密碼上限 64 字元（`wifi_known.h:38-39`）。
- 排序是「**最近一次加入成功的那組排第一**」（most recently joined first，`wifi_known.h:24`）。
  每成功加入一組，`app.c:650-652` 的 `join_saved_network()` 就呼叫 `wifi_known_remember()` 把它搬到第一位，
  所以順序是自動學習的「最近用過的在前」，不是加入順序、也不是手動優先序欄位。
- NVS namespace 是 `homehub`（`main/config_store.c` 的 `NS = "homehub"`），key 命名（`wifi_known.c:30-43`）：

  | key | 內容 |
  |---|---|
  | `ssid` | 第一組的 SSID（給只認一組的舊程式讀的相容 key） |
  | `password` | 第一組的密碼 |
  | `wifi_auth` | 第一組的網路種類，值是 `<kind>:<ssid>`（kind 後綁 SSID，防舊韌體改第一組時串錯） |
  | `wifi_hidden` | 第一組是否為隱藏網路（`1` 表示是） |
  | `wifi_others` | 其餘組別的 JSON 陣列：每筆 `{"s":SSID,"p":密碼,"a":kind,"h":true?,"proxy":{...}?}`（`wifi_known.c:143-160`） |
  | `wifi_channel` | 第一組上次連上的 channel（快速重連用，換第一組時清除） |
  | `wifi_proxy` | 第一組的 proxy 設定 JSON，內含 `"ssid"` 綁定（見 1.7） |
  | `wifi_trial` / `wifi_trial_f` / `wifi_trial_o` | 試用中網路的名單＋試用前的備份快照（見 1.5） |

- 第一組用獨立 key、其餘組塞一個 JSON 的設計是為了最大化舊韌體相容，也讓「換第一組」有斷電安全的寫入順序
  （`wifi_known.c:383-514` 的 `save_locked()`，先把新舊兩組都寫進 `wifi_others` 再換第一組的 key）。
- `wifi_others` 的 JSON 總長上限 4000 bytes（`wifi_known.c:51`），存不下時從最舊的那組開始丟棄並記 log
  （`wifi_known.c:348-374`）。8 組短 SSID＋短密碼的日常情況遠遠用不到這個上限。
- auth kind 共四種加兩種保留值（`main/wifi_known_auth.h:28-35`）：`OPEN`（無密碼開放）、
  `OWE`（增強開放，不用密碼但加密）、`PSK`（WPA2（含 WPA2/WPA3 過渡模式的 AP））、
  `SAE`（WPA3 專用）、`UNKNOWN`（種類不明，不加入）、`UNSUPPORTED`（不支援的種類，不存）。
  驗證規則在 `wifi_known_auth.h:61-65`：開放／OWE 必須沒密碼，PSK／SAE 必須有密碼，
  UNKNOWN 兩邊都不收——**密碼讀不到時絕不把網路當開放網路加入**，這是刻意防呆。
  舊記錄若沒存 kind，從密碼有無推斷：有密碼當 PSK、沒密碼當 OPEN（`wifi_known.c:91-94`）。
- 每組記錄的記憶體結構 `wifi_known_net_t`（`wifi_known.h:41-47`）：SSID 33B＋密碼 65B＋
  proxy 結構約 264B＋auth＋hidden，約 372B；整張 8 組清單約 3.0KB，讀寫時在 heap 上配置、用完歸還
  （`wifi_known.c:529` 的 `update()` 一次配置兩張清單約 6KB 瞬時，是操作瞬間值，非常駐）。

### 1.2 優先序到底怎麼定

三層語意，要分清楚：

1. **清單順序 = 最近加入成功優先**（見 1.1）。這是「預設順序」，只在幾處當 tie-breaker 或探測順序。
2. **實際挑選順序 = 掃描結果裡訊號最強的已存網路先試**（`app.c:751-771` 的 JOIN_ANY 主迴圈）。
   流程是：先直連快取的 AP（見 1.3）→ 再用上次的 channel 探第一組 → 掃描全部頻道，
   把掃到的已存網路依 RSSI 由強到弱試（上限 `WIFI_JOIN_TRIES = 3` 組，`app.c:173`）→
   最後才對隱藏網路用指定名稱逐一探測（`app.c:780-798`）。
   所以**家裡和辦公室同時在範圍內時，選的是當下訊號較強的那組，不是清單第一組**；
   只有一組在範圍內時就直接用那組，不受順序影響。
3. **手動指定例外**：在設定頁點選某個網路加入（見 1.6）會走 `JOIN_FIRST` 模式，只試那一組
   （`app.c:701-707`），且 keeper 會記住這次是「人選的」(`s_chosen`)。

一個副作用：訊號強度挑選＋成功後搬到第一位，兩組網路訊號接近時順序可能來回跳動，
但結果都是「連上其中一組」，不影響可用性。

### 1.3 開機、重連與 fallback 行為

**`reconnecting (first: CHT8506)` 的 `first` 是清單第一組的 SSID，只是開機 log 在告訴你
「NVS 裡有已配對的網路，第一組是這一組」**（`app.c:5976`，前面 `app.c:5968-5975` 讀 `ssid` key）。
它不是「只連這一組」的意思——緊接著開機實際走的是 `join_saved_networks(JOIN_ANY_CACHED)`
（`app.c:5993-5996`：已設定完成且 boot scan 有跑就用 JOIN_ANY_CACHED，否則 JOIN_ANY），
會掃描並在**任何一組在範圍內的已存網路**中挑選，本專案那次 log 只有一組所以看不出差別。

開機加入的四段路徑（`app.c:673-805` 的 `join_saved_networks`）：

1. 目標：第一組。若它的 AP 有快取且上次 RSSI ≥ −75 dBm（`WIFI_QUICK_MIN_RSSI`，`app.c:176`），
   直接連快取的 BSSID，不掃描（`app.c:716-726`，預算 `WIFI_REJOIN_MS = 12000` ms）。
2. 否則用已存 channel 對第一組做單頻道探測，RSSI ≥ −75 才連（`app.c:730-742`）。
3. 全頻道掃描（或用開機掃描快取），在掃到的已存網路裡依 RSSI 強弱逐一試，
   每組分到的時間是剩餘預算除以剩餘組數、但至少 8 秒（`WIFI_JOIN_TRY_MIN_MS`，`app.c:174`），
   整輪上限 3 組嘗試（`WIFI_JOIN_TRIES`，`app.c:173`）。
4. 掃不到的隱藏網路用名稱探測（hidden 優先、第一組殿後），找到才存成 hidden。

總預算：開機 `WIFI_CONNECT_TIMEOUT_MS = 60000`（`app.c:167`）；Muse keeper 重試時用 20 秒
（`main/muse_glue.c:106` 的 `CONNECT_TIMEOUT_MS`，經 `app_wifi_join_saved` 傳入）；
純 Link 模式的 heartbeat 重試也是 20 秒（`app.c:4568`，但 AI Passport 是 Muse 模式，
走 keeper，這條不適用，見下）。

**連線中途 AP 消失／掉線怎麼辦**——分兩個層次：

- **底層（wifi_mgr）**：曾經成功拿到 IP 之後（`s_keep_connected = true`），掉線就由
  `wifi_mgr.c:411-415` 排程「用**同一份連線設定**」自動重連，退避從 1 秒指數加倍、上限 60 秒
  （`wifi_mgr.c:81-82, 236-253`），拿到 IP 後歸零（`wifi_mgr.c:433`）。若是釘選的 AP 不見了
  （`NO_AP_FOUND` 系列），`unpin_bssid()`（`wifi_mgr.c:291-310`）會解除 BSSID 釘選、
  改全頻道掃描找同 SSID 的其他 AP；若是快掃訊號低於 −75 dBm 的門檻而失敗，
  `drop_rssi_floor()`（`wifi_mgr.c:262-279`）會放寬門檻再掃。**這一層永遠不換 SSID**，
  只在同一個 SSID 內打轉。
- **上層（Muse keeper，`main/muse_glue.c` 的 `keeper_task`）**：AI Passport 是 Muse 模式，
  Wi-Fi 守護是 keeper 而不是 Link 的 `link_keep_wifi`（後者在 `#if !CONFIG_MUSE_ENABLED` 下，
  `app.c:4566-4615`，而且它的語意是「第一次連上之後就不再插手」，`app.c:4588`）。
  keeper 每 1 秒檢查一次（更快的有 notify 喚醒），發現沒連線且退避到期就呼叫
  `app_wifi_join_saved()` → `join_saved_networks(JOIN_ANY)`，也就是**從所有已存網路重新挑**，
  並在開始前呼叫 `wifi_mgr_disconnect()` 停掉底層的同 SSID 重連計時器
  （`app.c:697` 一帶；`wifi_mgr_disconnect` 在 `wifi_mgr.c:724-730` 會把 `s_keep_connected` 關掉）。
  退避分兩種：連得上網路但連不上（掃到卻加入失敗，`APP_WIFI_FAILED`）5 秒起、加倍到 60 秒，
  螢幕亮著時上限壓在 15 秒（`muse_glue.c:107-109, 833-842`）；一組都不在範圍內
  （`APP_WIFI_NOT_NEARBY`）30 秒起、加倍到 10 分鐘，螢幕亮著時上限 60 秒
  （`muse_glue.c:112-114, 823-832`），且 10 秒內（`AWAY_FRESH_US`）剛掃過就跳過重複掃描。
  按 talk 鍵或喚醒螢幕會 `muse_wifi_apply()` 立刻重試、不等退避（`muse_wifi_apply` 在
  `components/muse/muse_link.c:372-376`，實作是 keeper_kick，`muse_glue.c:278-280`）。

總結這層分工：**wifi_mgr 保證「同一個網路自己爬起來」，keeper 保證「這個網路不在了就換下一個已存網路」**。
把裝置從家裡帶到辦公室，家裡 AP 消失 → 底層先用最長 60 秒退避試同 SSID（找不到就放棄釘選）→
keeper 在退避到期時改走 JOIN_ANY → 掃到辦公室網路直接加入。所以場域切換在「舊網路真的消失」的前提下是通的。

底層 join 本身的同 SSID 重試：`wifi_mgr_connect()` 期間掉線，event handler 最多再試
`MAX_INITIAL_RETRY = 3` 次（`wifi_mgr.c:80, 398-410`）才回報失敗由上層換下一組。
快掃門檻 `-75 dBm` 的邏輯在 `wifi_mgr.c:259` 的 `FAST_SCAN_MIN_RSSI`。

**已知的 fallback 缺口在 L3 之上**：如果第一組網路「連得上、拿到 IP、但不能用」（例如辦公室的
captive portal、或 ISP 斷線但 Wi-Fi 活著），底層認為連線成功，keeper 的 `wifi_mgr_is_connected()`
為真就不會再挑網路；VM session 連不上時由 `app.c:4728` 起的 `muse_keep_vm_session()`
以 5→60 秒退避**永遠在同一個網路上重試 VM**（這就是 `MUSE_VM_RETRY_MIN_US` 所在）。
目前只有「剛配對的新網路」有解法——試用期機制（見 1.5），已用穩定的舊網路變成 portal 時沒有自動換下一組。
這是第二部分最小設計的主要目標。

### 1.4 同名雙頻、mesh 與漫遊

- **ESP32-C3 是 2.4 GHz-only 射頻**：`wifi_mgr_init()` 的 5 GHz 頻段設定被
  `#if SOC_WIFI_SUPPORT_5G` 包著（`wifi_mgr.c:464-466`），C3 上不存在此 capability，
  所以 5 GHz 的 AP 根本掃不到。同一個 SSID 同時廣播 2.4／5 GHz（家用路由器常見）時，
  裝置只看得到 2.4 的那個 BSSID，行為等同單頻，沒有額外處理——這不是韌體缺口，是晶片事實。
  `channel_hint_valid()` 雖然列了 5 GHz 頻道範圍（`wifi_mgr.c:221-226`），在 C3 上是死程式。
- **同頻同名多 AP（mesh／多節點）**：掃描結果先按 SSID 收合、每組 SSID 只留最強 RSSI
  （`wifi_mgr.c:840-882`，`SCAN_MAX_RECORDS = 40` 原始記錄收合成 ≤25 組），
  並按 auth 種類快取最強 BSSID（`cached_ap_locked`／`cache_ap_locked`，`wifi_mgr.c:149-175`）。
  連線時若有快取就釘選該 BSSID＋channel 走快掃（`wifi_mgr.c:575-611`），
  否則用上次成功的 channel 快掃（門檻 −75 dBm，掃不到再放寬），最後才全頻道掃描依訊號挑。
  上次真正連上的 AP 也會寫回快取（`cache_connected_ap`，`wifi_mgr.c:185-192`），掉線時把它的
  RSSI 更新成掉線當下值（`wifi_mgr.c:197-206`），避免一掉線又衝回同一個弱節點。
  所以 mesh 下「換到比較近的節點」是靠**掉線後重連時重新挑**實現的。
- **連著的時候主動漫遊：沒有做。** 連線中不存在週期性背景掃描（搜尋 `scan_and_cache` /
  `scan_and_merge_cache` 的呼叫點只有開機掃描 `app.c:5838` 與 BLE 掃描結果回填 `app.c:2897`，
  以及設定頁的手動掃描）。keeper 只在「沒連線」時動作（`muse_glue.c` keeper_task 的 join 分支），
  ap_fits_join 的弱訊號門檻也只在加入當下判斷。所以目前 AP 訊號變弱但還連著，不會主動切到
  「同 SSID 更強的節點」或「另一個已存 SSID」，要等它真的掉線。第二部分提案的第二階段才做這件事。

### 1.5 配對新增網路與試用／回滾

BLE 配對（provision_v2）新增網路的流程在 `app.c:2526` 起的 `on_provision()`，Wi-Fi 相關步驟：

1. 先用手機給的密碼＋種類（或裝置自己掃描判定種類）實際加入該網路
   （`app.c:2659`，`wifi_mgr_connect`，預算 60 秒）。加入失敗直接回 `wifi_failed`，不存任何東西。
2. 加入成功後呼叫 `save_setup_wifi()`（`app.c:872-881`）：先取備份快照、開啟試用（trial），
   再呼叫 `remember_joined_wifi()`（`app.c:853`）→ `wifi_known_remember()`（`wifi_known.c:583-587`），
   把新網路放第一位、舊網路順序保留在後面、超過 8 組丟最舊。**所以每次成功配對都是 append 且立即啟用**
   （新網路成為第一組、當下就正在用它），不需要額外「套用」步驟。
3. 試用期（trial）：從存入前就啟動，備份寫在 `wifi_trial` 等三個 key
   （`wifi_known.c:696-729`）。`wifi_trial_tick()`（`app.c:4630-4670`，heartbeat 呼叫）判定：
   若 Muse 在這個網路上應答過（VM session 正在跑、或 API 有回應且時間在本網路加入之後），
   試用通過、保留新網路；若加入滿 `WIFI_TRIAL_US = 120 秒`（`app.c:4619`）還沒應答，
   或設定根本沒完成，就 `wifi_known_trial_revert()` 把整個清單還原成配對前快照、
   斷開目前網路，由 keeper 重新加入舊網路（`app.c:4663-4670`）。
   斷電也不怕：試用備份本身存在 NVS，下次開機 heartbeat 續判。
4. 配對整體失敗（後續 token／VM 驗證不過）時，`on_provision` 的收尾路徑呼叫
   `put_back_setup_wifi()` 把清單還原並用 `give_back_trial()` 把試用狀態交還給配對前狀態
   （`app.c:2843` 一帶、`app.c:894-910`）。OTA 在配對中觸發時同一套收尾（`app.c:2692, 2697`）。
5. 人在設定頁手動改網路（`app_wifi_set_credentials`，`app.c:4692-4714`）會直接結束試用
   （`wifi_known_trial_end()`），revert 永遠不會蓋掉人的手動修改；手動刪除網路同理
   （`edit_forget` 回傳結束試用，`wifi_known.c:589-605`）。

**手機 App 能不能一次配多組？** 協議面：一次 provision_v2 只帶一組 SSID。
已設定好的裝置可以再走一次完整 BLE 配對（re-provisioning）：`app.c:2584-2594` 起是
「已設定裝置重新設定」流程——舊設定先封存（journal），新設定 commit 前都還在；每個配對 session
只能成功一次（已消費的 session 再送 provision_v2 會被拒，`app.c:2579-2582`），要再配一組需要新的
配對 session＋按鍵確認。也就是說**從手機加第二組是可行的，但走的是「重新完整設定」流程
（連 token 一起），不是輕量的「只加一個網路」**。手機 App 本身有沒有提供這個入口，Android／iOS 原生碼不在本次審計範圍（見不確定點）。

### 1.6 裝置端入口（選單能不能切網路）

分兩個介面，能力差很多：

- **三鍵選單**（`components/muse/muse_menu.c`，AI Passport 的原生操作面）：選單項目含 `Wi-Fi`
  （`muse_menu.c:122`），但它只有兩種行為——顯示狀態值（`muse_menu.c:338-341`，
  讀 `muse_wifi_status` 的連線中 SSID）與按左右鍵切換 **Wi-Fi 開／關**
  （`muse_menu.c:595-597` 的 `muse_settings_set_wifi_on`）。**沒有網路選擇器，不能在選單裡換已存網路。**
- **完整設定頁**（`components/muse/muse_settings_ui.c`，LVGL tile 介面）：Wi-Fi 頁
  （`muse_settings_ui.c:1565-1579`）有開關、狀態、已存網路清單、掃描按鈕（`on_wifi_scan`）、
  「Other network…」手動輸入。掃描列表點一個網路（`on_wifi_ap`，`muse_settings_ui.c:1345-1355`）
  就直接以該網路加入（secured 會跳密碼輸入框），這本來就是「切換網路」的入口；
  已存清單點兩下是刪除該組（`on_wifi_saved`，`muse_settings_ui.c:1372-1383`，防誤刪設計）；
  每組已存網路還能進 "Configure Proxy"（`muse_settings_ui.c:1493`）。
  這些動作最後都走 `muse_settings_set_wifi()` → keeper 的 JOIN_FIRST。

  但 AI Passport 沒有觸控（板定義 `touch = false`），只能靠三鍵以按鍵導覽＋螢幕鍵盤輸密碼打字。
  程式路徑存在，實際上好不好用要在實機上驗（見不確定點）。輸入處理總管在
  `components/muse/muse_input.c`，AI Passport 的按鍵映射是 OK=talk、DOWN=aux（開選單）、UP=up
  （`boards/board_ai_passport.c` 的 `key_edges`）。

### 1.7 帶查：provision 的 proxy 欄位是什麼

provision_v2 可以帶一個 `proxy` 物件（`proxy_present`，`main/ble_server.c:614-618` 解析，
非法就回 `error_invalid_proxy`）。內容是 HTTP 或 SOCKS5 proxy 的 host／port／username／password
（`components/network_proxy/include/network_proxy.h:22-37`，OFF／HTTP／SOCKS5／INVALID 四種狀態）。

- **存哪**：綁在「某一組網路」上，不全域。第一組存在 NVS `wifi_proxy` key（JSON 內含 ssid 綁定）；
  非第一組存在 `wifi_others` JSON 的 `"proxy"` 欄位（`wifi_known.c:150-154`）。
  配對帶 proxy 時，加入成功後先 `network_proxy_set_active()` 立即套用（`app.c:2668`），
  再在 `save_setup_wifi` 裡用 `wifi_known_set_proxy()` 存進該組記錄（`app.c:878`）。
- **何時用**：每次 `wifi_mgr_connect()` 加入某網路時，呼叫 `wifi_known_join_proxy()`
  取該網路的 proxy 並 `network_proxy_set_active()`（`wifi_mgr.c:620-623`），之後的 TLS 連線
  （VM API、session）走 `network_proxy_open()`。裝置設定頁也能替任一已存網路改 proxy
  （見 1.6 的 Configure Proxy，走 keeper 的 `save_proxy`）。
- **安全規則**：proxy 只在「同種類」之間沿用——同一個 SSID 從 secured 變 open（或反過來）
  就丟棄 proxy（`wifi_known.c:80-87` 的 `same_kind`），避免 proxy 帳密被送到同名但沒加密的網路。
  proxy 連不上時是 fail-closed，不會偷偷直連（`network_proxy.h:48-49` 註解）。
- **對多場域的意義**：這是現成的「每組網路各帶出場域設定」機制。辦公室要走 proxy、家裡直連，
  可以靠「不同 SSID 組各存一份 proxy」達成，不用改韌體。Boss 目前家裡網路應該是沒帶 proxy 直連的狀態。

### 1.8 判定

現況是「**部分支援，需小改**」：

| 面向 | 現況 | 證據 |
|---|---|---|
| 儲存多組網路 | 已支援，8 組，最近成功者排第一 | `wifi_known.h:37`、`app.c:650` |
| 密碼／種類 | PSK／SAE／OWE／open 分別存，讀不到密碼不當開放網路 | `wifi_known_auth.h:61-65` |
| 開機自動挑網路 | 已支援，掃描後訊號最強優先、隱藏網路殿後 | `app.c:751-798` |
| 場域移動切換 | 已支援（舊網路消失為前提），keeper 換下一組 | `muse_glue.c` keeper_task、`app.c:4781` |
| 主要網路失敗 fallback（連不上） | 已支援，一輪最多試 3 組 | `app.c:173, 751` |
| 主要網路失敗 fallback（連上但不能用） | **缺口**：只有新配對網路有試用退回，已穩定網路變 captive portal 不換 | `app.c:4728` vs `4619, 4630` |
| 連線中漫遊 | **缺口**：連著不掃描、不換 AP／SSID | 呼叫點盤點見 1.4 |
| 配對新增一組 | 已支援（append＋立即啟用＋試用回滾），但手機路徑是完整重配 | `app.c:872-881, 2526` |
| 裝置端切換入口 | 設定頁有（掃描列表點選），三鍵選單只有開關 | `muse_settings_ui.c:1345`、`muse_menu.c:595` |
| 每組網路獨立 proxy | 已支援 | `wifi_mgr.c:620-623` |

## 第二部分：最小設計提案

兩個缺口（L3 fallback、連線中漫遊）的修法都不需要新機制，沿用現有的 join 與 keeper 架構。
建議分兩階段，第一階段先做 L3 fallback（價值最高、改動最小），第二階段漫遊擇日再議。

### 2.1 第一階段：連上但不能用時的 fallback

**要解決的情境**：目前網路的 Wi-Fi 通、IP 有拿到，但 Muse 的 VM／API 連不上
（captive portal、ISP 斷線、DNS 壞掉），裝置在同一組網路上無限重試（`muse_keep_vm_session`）。

**狀態機**（新增狀態都放在 keeper／heartbeat 螢幕，不動 wifi_mgr 底層）：

```text
HEALTHY ──(Wi-Fi 已連線，但 VM session 與 API 皆無應答，計數達到門檻)──▶ SUSPECT
SUSPECT ──(應答恢復)──▶ HEALTHY（計數歸零）
SUSPECT ──(門檻再到：例如應答中斷滿 120 秒，對齊 WIFI_TRIAL_US 先例)──▶ PROBE_NEXT
PROBE_NEXT ──(取得清單快照 → wifi_mgr_disconnect → join_saved_networks，排除目前 SSID)──▶
    ├─ 換到新網路且 Muse 應答 → HEALTHY（接受新順序；join 成功本來就會把新網路搬到第一位）
    ├─ 換到新網路但仍無應答 → 依同樣邏輯再試下一組，直到已存網路試完
    └─ 全部試完或無下一組 → RESTORE（wifi_known_put_back 快照還原順序）→ COOLDOWN
COOLDOWN ──(退避到期，沿用 keeper 5→60 秒)──▶ 回到原網路加入流程（JOIN_ANY 照常）
```

設計要點：

- **判定「不能用」直接沿用試用期的既有判準**：`noise_ctrl_is_connected()` 或
  `vm_api_last_answer_us() >= joined_at`（`app.c:4655` 的寫法），不新增心跳協議。
  門檻參考：連續 VM 重試失敗 3 輪、或加入後 120 秒無任何應答（比照 `WIFI_TRIAL_US`）。
  門檻不能太低——VM 剛喚醒時本來就比較慢（`muse_keep_vm_session` 註解有寫）會誤判。
- **試探前先快照、失敗還原**：用既有的 `wifi_known_snapshot()`／`wifi_known_put_back()`
  （`wifi_known.h:79-85`），跟試用期同一套基礎設施，不需要新的 NVS key。
  全部試完都不能用時還原成原順序，避免一輪壞網路把好順序洗掉。
- **排除目前 SSID 一輪**：`join_saved_networks` 現在沒有「排除名單」參數（`app.c:673`），
  最小改法是在進入 PROBE_NEXT 前把目前 SSID 從挑選候選中排除——兩種做法：
  （a）給 `join_saved_networks` 加一個 `exclude_ssid` 參數（NULL 表示不排除），
  挑選迴圈（`app.c:751-771`）跳過該組；改動集中在一個函式，是首選。
  （b）不動 join 函式，PROBE_NEXT 直接指定下一組的 SSID 走 JOIN_FIRST 逐組試，
  邏輯寫在新函式裡。改動面更小、但重複了既有的掃描與退避。
  建議 (a)：參數一個、迴圈一個條件，現有呼叫端全傳 NULL 即可，行為不變。
- **落點**：主邏輯加在 `app.c` 的 `wifi_trial_tick()` 旁邊（新函式如 `wifi_health_tick()`，
  heartbeat 內 `app.c:6074` 一帶呼叫），因為它已經持有操作閘、連線時間、VM 應答時間的判準；
  真正觸發重連時用既有的 `s_link_wifi_left` 或 keeper_kick 機制讓 keeper 接手
  （`wifi_trial_tick` 的 revert 已經這樣做，`app.c:4667-4668`，照抄即可）。
  `wifi_known.c`／`wifi_mgr.c` 不用改。
- **防誤傷**：PROBE_NEXT 全程沿用 `s_join_cancels`／operation gate 機制（`app.c:660-671`），
  手機配對進行中時自動讓路；睡眠中（nap）不觸發，等醒來再判。

### 2.2 第二階段（選做）：連線中弱訊號漫遊

keeper 在螢幕亮著且閒置時、每 ≥60 秒最多一次：讀目前 RSSI（`esp_wifi_sta_get_ap_info`，
keeper 已有取 IP／SSID 的路徑），低於 −75 dBm（現成的 `WIFI_QUICK_MIN_RSSI`）且掃描發現
其他已存網路強 ≥15 dB（遲滯防來回跳）時，斷開換過去。掃描沿用 `muse_glue.c` 既有的
`scan_task` 通路（設定頁手動掃描同一條，`muse_glue.c:414` 的 `scan_task` 與 `441` 的 `op_wifi_scan`），
不新增背景掃描迴圈。價值主要是 mesh 大戶人家；Boss 的家裡單一場域場景用不到，列為選做。

### 2.3 不建議做的：手動優先序欄位

常有人想到「給家裡網路一個固定優先權」。現行「最近成功排第一＋掃描訊號挑選」已經是自動學習，
再加一個 pinned 欄位只在「兩組同時在範圍內、訊號接近、又堅持先用某組」時有意義，收益低。
若日後真的要，資料結構改法是：`wifi_known_net_t`（`wifi_known.h:41-47`）加 1 byte `pinned`，
JSON 加 `"pin":1`（`wifi_known.c:143-160` 的 `net_json`），`edit_remember`（`wifi_known.c:560-581`）
改成 pinned 的排前面。成本見 2.4，但建議先不要做。

### 2.4 記憶體預算

原則：**零新增常駐大緩衝**。回合進行中 largest 只剩約 10KB（serial12 的 turn heap 行），
開機 largest 約 43–45KB，所以新增只能用小狀態＋沿用既有暫時配置。

| 項目 | 常駐新增 | 瞬時新增 | 備註 |
|---|---|---|---|
| 第一階段 L3 fallback | 約 100–200B（計數器、時間戳、排除旗標，static） | 0；沿用 join 既有的清單（約 3.0KB）＋掃描清單（40 組 × 約 36B ≈ 1.4KB）暫時配置，結束歸還 | 快照走既有 `wifi_known_snapshot` 的 heap 配置，同屬 join 操作瞬間 |
| 第二階段漫遊 | 0（用既有 scan_task 的 task stack 配置） | 0（重用設定頁掃描的暫時緩衝） | 只在閒置螢幕亮時觸發 |
| pinned 欄位（不建議先做） | 0 | 每組 +1B（8 組 +8B）、NVS 每組 JSON +約 8B | 4000B 的 `wifi_others` 上限遠遠用不到 |
| proxy 新欄位 | — | — | 已存在，不用加 |

以 `wifi_known_net_t` 精確一點算：SSID 33＋password 65＋`network_proxy_config_t`
（type 4＋host 128＋port 2＋username 64＋password 64，對齊後約 264）
＋auth 4＋hidden 1（padding）≈ 372B；整表 8 組 ≈ 2.98KB，加 count 欄位。

驗證方式（實作階段再做，本輪不執行）：雙網路真機測試——家裡網路（正常）＋一顆 AP 只給 DHCP
不通外網（或用防火牆切斷 VM 方向）當第二組，確認 SUSPECT→PROBE_NEXT→RESTORE 三條路徑的 log；
再測單網路時行為與改版前一致（不誤觸發）。

## 第三部分：擴充面盤點

可行等級說明：高＝不用改程式或只改設定；中＝小 patch 可達、代價可控；低＝要動核心或 RAM 不允許。

### 3.1 sdkconfig 可調項對 AI Passport 的實際影響

| 項目 | 現況／預設 | 在哪改 | 等級 | 證據 |
|---|---|---|---|---|
| 音量 | 預設 70（`CONFIG_MUSE_DEFAULT_VOLUME`）；NVS `volume` 覆蓋 | 設定頁 Sound 滑桿、按鍵選單 Volume 項、NVS；改預設值要重刷 | 高（已有入口） | `muse_settings.c:62, 208`；選單 `muse_menu.c` 的 ITEM_VOLUME |
| 麥克風增益 | 預設 30 dB（調校值，非 Kconfig）；NVS `mic_gain`，範圍 0–36 dB、步進 3 dB | 設定頁 Sound 滑桿（0–12 檔 ×3dB）、選單 Mic gain 項 | 高 | `muse_settings.h:45-46`；`muse_settings.c:64, 212` |
| 亮度 | 預設 100；NVS `bright`，範圍 10–100 | 設定頁 Display 滑桿、選單 Brightness 項 | 高 | `muse_settings.c:65, 218`；`muse_settings_ui.c:2096` |
| 螢幕休眠 | 預設 120 秒（程式常數，非 Kconfig）；NVS `sleep_s` | 設定頁 Display 的 Never／10s／30s／1min／2min／5min、選單 Auto-sleep 步進 | 高 | `muse_settings.c:66`；`muse_settings_ui.c:321-323`；`serial8` 的 `sleep 120s` 即此值 |
| UI 語言 | 編譯期三選一（EN／VI／PT-BR），AI Passport 是 EN；Muse 的回覆語言不受此影響（看你說什麼語言） | 只能改 Kconfig 重刷；沒有執行期切換 | 中（要重刷） | `components/muse/Kconfig` 的 `MUSE_UI_LANGUAGE` choice；建置 sdkconfig `CONFIG_MUSE_UI_LANG_EN=y` |
| BLE（手機配對）開關 | NVS `ble_on`；但已設定裝置開機時 keeper 強制關閉配對 BLE（`muse_glue.c` keeper_task 開機段），設定頁開關只活到下次重啟 | 設定頁 Bluetooth 頁 "Phone setup" 開關、選單 Phone setup 項 | 高（但語意受限） | `muse_settings.c` ble_on；`muse_glue.c` 的 "registered; phone setup BLE off at boot" |
| Wi-Fi 開關 | NVS `wifi_on` | 設定頁 Wi-Fi 頁開關、選單 Wi-Fi 項（toggle） | 高 | `muse_menu.c:595-597` |
| 文字大小 | NVS `text_sz5`，五段（超小到超大） | 設定頁 Display 的 Text size 滑桿 | 高 | `muse_settings.c` TEXT_SIZE_KEY |
| voice 參數 | 即時通話（`MUSE_REALTIME_VOICE`）與 Link voice session（`HOMEHUB_VOICE`）都 `depends on SPIRAM`，本板沒有 PSRAM 故不可用；按了送的 toggle 模式（`MUSE_VOICE_NOTE_TOGGLE`）是編譯期開關，預設關。實際可調的 voice 面就是上面的音量／麥克風增益，加上按住錄音的 UX | toggle 要重刷；增益／音量已有入口 | 低（即時通話）／中（toggle 重刷） | `main/Kconfig.projbuild:814-816`；`components/muse/Kconfig` 的 REALTIME_VOICE |
| 開發用 Wi-Fi 覆寫 | `CONFIG_HOMEHUB_WIFI_SSID/PASSWORD` 預設空；一經設定，keeper 完全不碰 Wi-Fi（`WIFI_OVERRIDE`，`muse_glue.c:666`），多網路功能等於關閉 | 只能編譯期設定，不建議日常使用 | 低（破壞多網路） | `main/Kconfig.projbuild:100-111` |
| token 定期刷新 | `CONFIG_HOMEHUB_TOKEN_REFRESH_INTERVAL_DAYS=30` | 編譯期 | 中 | `main/Kconfig.projbuild:131` |
| 字型 | Montserrat 12（`CONFIG_LV_FONT_MONTSERRAT_12`）＋CJK fallback 在 flash（`CONFIG_MUSE_CJK_FONT=y`） | 編譯期；CJK 佔 flash 不佔 RAM | 中 | `devices/sdkconfig.muse-ai-passport` |

一句話：Boss 日常想調的（音量、麥克風、亮度、休眠、Wi-Fi/BLE 開關）全部已有選單或設定頁入口，
不用重刷；只有語言、voice toggle、字型、刷新天數是編譯期項目。

### 3.2 自訂 commands_v2 指令

**註冊與分派的程式路徑**（`main/noise_control.cpp`）：

- 宣告：在 `link.register` 組 `commands_v2` 時用 `add_command()`（`noise_control.cpp:2080` 起）。
- 分派：收到 `link.invoke` 後（`handle_invoke_request`，`noise_control.cpp:2704` 起的
  `handle_invoke_request` 函式）順序是：`PRODUCT_CONTROL_INVOKE` 官方擴充勾（`noise_control.cpp:2762`）
  → `device.health`／`device.guide` 本地處理 → `s_command_cb` 回呼（`app.c:3884` 的 `on_ws_command`，
  在 `app.c:5405` 與 `app.c:5655` 註冊）。

**AI Passport 實際宣告的指令只有兩個**（建置旗標盤點＋二進位字串核對）：

| 指令 | 宣告 | 說明 |
|---|---|---|
| `device.health` | 有（`noise_control.cpp:2080`） | 電量、電壓、充電狀態、Wi-Fi／session 中斷事件。AI Passport 有 CW2017 電量計，讀得到真值（板定義見 `board_ai_passport.c` 的 `read_power`） |
| `device.guide` | 有（`noise_control.cpp:2086`） | 回傳本建置的 guide Markdown（`devices/guides/muse.md` 經 `muse_device_guide_assemble` 組裝嵌入，`main/CMakeLists.txt:231-235`）。內容是通用版（螢幕＋語音備忘錄），不是 AI Passport 專屬 |
| `display.*`（draw_url／draw_file／show_animation／show_image） | **沒宣告**：`HOMEHUB_DISPLAY_COMMANDS` 的預設條件要 `SPIRAM`（`Kconfig.projbuild:921`），本板關閉 | 螢幕只能播韌體自己的畫面，Muse 不能遠端畫圖 |
| `device.discover`／`net.forward` | 沒宣告：要 `HOMEHUB_TUNNEL`，本板關閉（`CONFIG_HOMEHUB_TUNNEL=n`） | 不能當家庭網路橋 |
| `face.set` | 沒宣告：要 SPIRAM（`Kconfig.projbuild:928-931`） | 不能換自訂錶面圖 |
| `voice.configure` | 沒宣告：要 `HOMEHUB_VOICE`（SPIRAM） | 不能遠端調音量（但裝置本機選單可調） |
| `sensors.read`／`camera.capture`／`ble.*`／`app.run` | 都沒宣告：各要對應感測器板／相機／BLE central／WASM，本板皆無 | — |

handler 還存在但沒宣告的（Muse 照宣告清單呼叫時不會用到；硬呼叫才進 handler）：
`device.list_vms`、`device.set_vm`、`device.reset_vm`、`device.unpair`、`bug.report`
（`app.c:3884` 起的 `on_ws_command` 分支，建置有 `HOMEHUB_SUPPORT_BUG_REPORT=y`）。

**加自訂指令的三條路**：

1. **官方擴充勾（首選）**：`PRODUCT_CONTROL_*` 機制（`esp32/cmake/project.cmake:58`、
   `main/CMakeLists.txt:120-128`）——外部 component 提供 header／impl，三個勾分別是
   宣告（`noise_control.cpp:2451-2452`）、執行分派（`2762`）、尾段含入（`2500-2501`）。
   零改上游檔、跟上游合併最省事。等級：中（要建置整合，但這是設計好的路）。
2. **本專案 patch**：在 `noise_control.cpp` 加 `add_command`、在 `app.c` 的 `on_ws_command`
   加分支，跟現有 0001–0007 同一模式。最快，但每跟一次版都要重整 patch。等級：中。
3. WASM apps（`app.run`）：要開 `MUSE_APPS=1` overlay，本板未驗證且 RAM 吃緊，不建議。等級：低。

**AI Passport 硬體能餵的自訂指令候選**（都免新增感測器）：Wi-Fi 診斷（目前 SSID／RSSI／已存網路清單／
proxy 設定）、電量＋heap 健康快照（`device.health` 的擴充）、背光閃爍或定時熄屏（板上沒有狀態 LED，
背光是最接近的「燈」）、按鍵事件或電量計原始值。板上沒有溫度／氣體感測器，「讀某感測器」沒有硬體可讀。

**記憶體代價估計**：同步小指令（讀狀態、回 JSON）幾乎免費——handler 本體 flash 約 0.5–2KB、
執行時沿用 session task 既有的 JSON 解析路徑，常駐 RAM 0 新增（回應是暫時配置）。
要注意的是 register 本身：宣告越多，register JSON 越大，本專案有 8KB 上限與既有的
preallocated buffer 策略（`noise_control.cpp:2460-2472`），每條指令宣告約數百 bytes 字串，
加個位數條沒問題。非同步指令（長時間下載、拍照那種）要另開 task＋緩衝，在本板屬高風險，避開。

### 3.3 螢幕／UI 可改範圍

- 顯示路徑：LVGL 9＋`esp_lv_adapter`，板定義在 `boards/board_ai_passport.c`：
  240×320 ST7789、單緩衝 12 條掃描線（約 5.6KB）、圓角每幀遮角、背光 PWM（GPIO21）、
  `flat_menu_hints`（小螢幕省 RAM 的扁平選單提示）。RAM 已是最省配置（單緩衝非雙緩衝）。
- 可改的表層：文字大小（選單可調，見 3.1）、亮度、休眠、主題——但 `MUSE_UI_THEME`
  未開（建置 sdkconfig 關閉），開主題色要重刷驗證。狀態畫面（face／READY／CAN'T REACH MUSE 等）
  的文字與圖示在 `components/muse/muse_ui.c`、`muse_home.c` 一帶，屬上游核心 UI，改版成本高。
- 遠端畫圖（`display.*`）：本板關閉（SPIRAM 依賴，見 3.2）。若要開，需要先解 JPEG 解碼的那塊 RAM
  （ROM JPEG 或軟體解碼都要暫時緩衝），在 largest 回合中只剩 10KB 的現況下風險高。等級：低。
- 自訂錶面圖（`face.set`）：同樣關閉。等級：低。

### 3.4 OTA：為什麼關、能不能開

- **Partition 本身已經是雙槽 OTA 配置**，不用改：AI Passport 用 `partitions_muse_8mb.csv`
  （`devices/sdkconfig.muse-ai-passport:34` 指定），`ota_0`／`ota_1` 各 0x3E0000（約 3.97MB），
  另有 `otadata`、`nvs`、`phy_init`、`prod_data`／`prod_bak`。目前韌體 bin 是 3,674,112 bytes，
  離單槽上限還剩 389,120 bytes（約 380KB，10% 餘裕），slot 大小不是問題。
  這塊板沒有用 `partitions_wg1200_dualboot.csv` 那種 dual-boot 配置，那是 WeatherXM 板的另一條路，
  與本板無關。
- **關閉的原因明寫在 overlay**：`devices/sdkconfig.muse-ai-passport:35-36`——
  「An update's download would need RAM the session already uses; untested here」
  （下載更新需要、但 session 已經在用的 RAM；在這塊板上未驗證），
  所以 `CONFIG_HOMEHUB_OTA_ENABLED=n`。全域預設（`sdkconfig.defaults`）同樣是關的
  （「Public builds do not accept OTA updates unless explicitly enabled」）。
- **能不能開**：partition 條件已滿足，唯一 blocker 是下載期間的 RAM。OTA 路徑在
  `main/ota.c`（`CONFIG_HOMEHUB_OTA_ENABLED` 守衛，`ota.c:44, 72` 等），
  下載用的是 esp_https_ota 那套，本來就會要 TLS＋寫 flash 的工作集。可能的作法是
  「下載前停掉 session、只留最小工作集串流寫入」，但這要實測 heap 才知道行不行——
  回合中 largest 只剩約 10KB 的現況下，樂觀估計也偏險。等級：中（partition ready，
  RAM 要先實測，可能需要為 OTA 保留一段專用緩衝的設計）。不急，USB 刷機目前可用。

### 3.5 設定持久化總覽

兩個 NVS namespace：`homehub`（Link 層，`config_store`）與 `muse`（Muse 層，`muse_settings`）。
設備上的對照心智模型：**`homehub` 管「連誰、認誰」，`muse` 管「畫面與聲音長怎樣」**。
注意兩邊各有一份 SSID／密碼的影子（`muse` 的 `ssid`／`pass` 是 keeper 的工作副本，
權威在 `homehub` 的清單，見 `muse_glue.c` 的 `load_creds`／`save_saved`）。

| 類別 | 存哪 | 內容 | 改法 |
|---|---|---|---|
| Wi-Fi 清單（SSID／密碼／種類／hidden／channel／proxy／trial） | NVS `homehub`：`ssid`、`password`、`wifi_auth`、`wifi_hidden`、`wifi_others`、`wifi_channel`、`wifi_proxy`、`wifi_trial*` | 上限 8 組（見 1.1） | 配對、設定頁、選單（開關） |
| 配對與身分（device token pair、setup_complete、VM 綁定、device key） | NVS `homehub`（`config_store`） | token 只在這層，值不入文件 | BLE 配對；重置配對清除 |
| 音量／喇叭開關 | NVS `muse`：`volume`、`speaker` | 預設 70（編譯期 `CONFIG_MUSE_DEFAULT_VOLUME`） | 選單／設定頁 |
| 麥克風增益 | NVS `muse`：`mic_gain` | 預設 30 dB，範圍 0–36 | 選單／設定頁 |
| 亮度 | NVS `muse`：`bright` | 預設 100，範圍 10–100 | 選單／設定頁 |
| 休眠秒數／充電時休眠 | NVS `muse`：`sleep_s`、`sleep_chg` | 預設 120 秒 | 設定頁 Display／選單 |
| Wi-Fi／BLE 開關 | NVS `muse`：`wifi_on`、`ble_on` | 預設 Wi-Fi 開、BLE 依配對狀態（見 3.1） | 選單／設定頁 |
| 文字大小 | NVS `muse`：`text_sz5` | 五段 | 設定頁 Display |
| 語言、字型、voice toggle、token 刷新天數、OTA 開關、開發用 Wi-Fi 覆寫 | **編譯期 sdkconfig**，不存 NVS | 改了要重刷才生效 | `sdkconfig.muse-ai-passport` 等 overlay |

### 3.6 盤點結論：最值得做的兩項擴充

1. **L3 fallback（第二部分第一階段）**——「連上但不能用」是目前唯一的真缺口，
   改動集中在 `app.c` 一個新函式＋`join_saved_networks` 一個參數，常駐成本約 100–200B，
   而且直接對應 Boss「主要網路失敗時 fallback」的原始問題。
2. **自訂 Wi-Fi 診斷指令（經 PRODUCT_CONTROL 勾或 patch）**——同步小指令幾乎零 RAM 成本，
   能讓 Muse（或 Boss 透過 Muse）遠端讀到目前 SSID／RSSI／已存網路／proxy 設定，
   等於給多場域使用裝上儀表板；同時也能驗證 keeper 的挑選行為是否如預期。

## 不確定點與未驗證項

1. **多網路路徑從未在實機跑過**：Boss 的 log（serial5／serial8）都只有 `CHT8506` 一組在清單裡，
   上述「換下一組」的行為是完整讀碼推論，沒有雙網路實機證據。keeper 與 wifi_mgr 底層退避的
   交接時序也是依程式碼判讀（keeper 在退避到期時呼叫 `wifi_mgr_disconnect` 停掉底層計時器），
   實際交接是否會有雙重嘗試的 log 雜訊，要雙網路實機才知道。
2. **完整設定頁在三鍵機板上的實際可用性未驗證**：程式路徑存在（掃描列表點選加入），
   但無觸控＋螢幕鍵盤打密碼的體驗沒有實測過。按鍵選單確定只有 Wi-Fi 開關（已讀碼確認）。
3. **手機 App 有沒有「加一組網路」的入口未查**：原生 App（`android/`、`ios/`）不在本次審計範圍；
   韌體端確定能接 re-provisioning，但 Boss 的 Muse app 是否露出這條路徑未知。
4. **OTA 的 RAM 行不行未實測**：只有 overlay 的一句註解說「未驗證、需要 RAM」，
   實際需要多少、停 session 後夠不夠，要開啟後量 heap 才知道。
5. 行號速查：本文行號以工作樹為準；若之後升級上游或重整 patches 行號會漂移，
   函式名（`join_saved_networks`、`wifi_trial_tick`、`keeper_task`、`on_ws_command`）是較穩定的定位錨點。
