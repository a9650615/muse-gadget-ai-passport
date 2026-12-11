# passport.show_card 資訊卡契約（2026-12-11，patch 0011）

範圍：`passport.show_card` 掛件指令＋上鍵回顧歷史，落在 patches `0011-passport-show-card-history-ai-passport.patch`（接續 0001–0010）。掛接層原則見 `docs/hook-architecture.md` §2/§4，本文只寫這兩功能的契約與記憶體帳。

## 邊界（先講做不到什麼）

- Muse App 的聊天卡片（例：`IMG_5095` 的天氣卡）是**伺服器端渲染的私有 UI 協定**，gadget 的 `link.invoke` 協定裡沒有這個通道，板子的韌體也沒有對應的解碼器。**像素級複製做不到，也不做。**
- 目標改為「同版面骨架的原生卡片」：頂部日期/副標列、主標題、一列大字、下方文字列與內文段落，用板子既有 LVGL 元件在 240×320 ST7789（單緩衝）上畫。
- 不啟用 `display.*`（要 SPIRAM/JPEG，`docs/firmware-extensibility.md` §3.3 已判低可行），不解 JPEG，不下載任何圖。卡片是純文字原生物件。

## 通用卡契約（不是天氣專用）

`passport.show_card` 是一張通用區塊骨架卡，欄位全是通用資訊單位，不含任何天氣/行程專屬語意。同一骨架涵蓋：

| 用途 | subtitle | title | rows | body | footer |
|---|---|---|---|---|---|
| 天氣 | 明天 12月12日星期六 | 參加婚禮 | 白天 25°C 上午有雨（big）、晚上 20°C 多雲 | 早上出門帶傘… | 台北天氣 |
| 行程 | 12月12日 下午 | 婚禮 | 時間 下午兩點、地點 晶華酒店 | 提前一小時出門 | 行事曆 |
| 提醒 | 今天 | 記得帶傘 | — | 下午三點前離開辦公室 | — |
| 狀態/數值 | 現在 | 電量 99% | Wi-Fi CHT8506、-52 dBm | 閒置中 | — |

### Payload schema（小 JSON，總文字上限 2048 bytes）

```json
{
  "title": "參加婚禮",
  "subtitle": "明天 · 12月12日 星期六",
  "rows": [
    {"label": "白天", "value": "25°C 上午有雨", "big": true},
    {"label": "晚上", "value": "20°C 多雲"}
  ],
  "body": "早上出門帶傘，下午雨就停了，不用厚外套。",
  "footer": "台北天氣",
  "duration_s": 30
}
```

| 欄位 | 型別 | 必填 | 語意與上限（UTF-8 bytes，超出截斷於字元邊界） |
|---|---|---|---|
| `title` | string | 否 | 主標題列（accent 色、Montserrat 20＋CJK fallback），上限 96 |
| `subtitle` | string | 否 | 最上方小列（如日期），上限 96 |
| `rows` | array | 否 | 每列 `{label?, value, big?}`；第一列 `big:true` 用大字（28），其餘文字列最多 4 列，超出回 `truncated:true`。每列合成文字上限 96 |
| `body` | string | 否 | 下方段落，上限 320 |
| `footer` | string | 否 | 最下方小字列（來源/時間），上限 64；單獨給 footer 不算內容 |
| `duration_s` | integer | 否 | 0–120，預設 20；0 = 直到按 talk、開選單或被新卡取代 |

缺省與錯誤策略（寫明，不默默降規）：

- 內容欄位全空（title/subtitle/rows/body 皆無或皆空字串）→ 回 `missing_param`，不顯示。
- 缺 `title` 是合法的：`body` 直接當純文字卡顯示（rows/body 照常排版）。缺任何單一欄位都不影響其餘欄位。
- 型別錯誤（title 非字串、rows 非陣列、列缺 string `value`、`duration_s` 非 0–120 數字）→ `invalid_params` 並指出欄位，不顯示、不截斷猜測。
- 總文字（title+subtitle+body+footer+各列 label/value）> 2048 bytes → `invalid_params`（卡是一眼掃過的摘要，不是長文）。
- 單欄位超上限 → UTF-8 安全截斷（不切壞多 bytes 字元），C0 控制字元（換行除外）剔除、tab 轉空白。emoji 在本建置無字型（`CONFIG_MUSE_EMOJI` 關），會顯示缺字方塊，help 已不鼓勵使用。
- 成功回包：`{ok:true, payload:{shown:true, big_shown, rows_shown, truncated, duration_s}}`。
- 顯示端未就緒（UI 未起來/緩衝配置失敗）→ `unavailable`。

版面順序（由上到下）：subtitle → title → big 列 → rows+body+footer（同一個 body label 內以換行組成）。字型：title/big 用 Montserrat 20/28 複本＋`caption_font()`（unscii-16＋CJK fallback）fallback 鏈，與回覆頁同一慣例——拉丁/數字大字、中文以 CJK 16px 呈現；其餘用 `caption_font()`。**不經 `muse_text_to_ascii`**（WG1200 notify 的折字會把中文變成英文替代字，本卡文字全程 UTF-8）。

關閉方式：`duration_s` 到期自動回狀態畫面；按 talk 開始新回合、開選單時立即關閉；新卡取代舊卡。板子無觸控，卡片不可點（WG1200 的 tap-to-dismiss 不適用）。

### 給 Muse 的呼叫指引（help／參數描述已寫入 register）

help 原文要點：240×320 螢幕資訊卡；subtitle/title/rows（label+value，至多一列 `big:true`）/body/footer；天氣、行程、提醒與任何一眼摘要適用；至少一內容欄位；`duration_s` 預設 20。參數 `rows` 的描述直接給出物件形狀 `{"label": string, "value": string, "big": boolean}`。

可預期的 Muse 呼叫偏差與韌體對應：rows 寫成字串陣列 → `invalid_params` 說明形狀，Muse 可在同對話自行修正；`big` 給字串 `"true"` → 不視為 true（`cJSON_IsTrue` 嚴格比對），照常列顯示；用 `duration_ms` 等未定義欄位 → 忽略，用預設 20 秒；全塞 `body` 純文字 → 合法，純文字卡。錯誤訊息都是完整句子，Muse 讀得到錯誤碼與說明。

## 歷史回顧（上鍵）

### 三鍵對應（查證結果）

AI Passport 三鍵在板定義 `key_edges`（`boards/board_ai_passport.c`）：OK → `MUSE_BTN_TALK_PRESS`（PTT）、DOWN 鍵 → `MUSE_BTN_AUX_PRESS`（aux：開選單/選單下移）、UP 鍵 → `MUSE_BTN_UP`（無 release）。DOWN 鍵**不**產生 `MUSE_BTN_DOWN` 事件。

- 選單關閉時，UP 原本只走 `keyboard_buttons()` 轉發 `muse_menu_key(MUSE_MENU_UP)`，選單 task 在關閉時忽略它——閒置 UP 是空閒鍵，是回顧的著力點。
- 選單開啟時，UP/DOWN(aux) 是選單導覽，回顧絕不搶：`muse_ui_history_step()` 在選單開啟、turn 進行中（LISTENING/THINKING/SPEAKING）、配對確認畫面、非 face tile 時一律回 false，按鍵維持原語意。

### 記錄來源與環形緩衝

兩種來源，存進同一個 4 筆環形緩衝（新蓋舊，依序「新→舊」）：

1. **Muse 回覆**：chat-link 回合在 `end_turn()`（`muse_chat_link.c`）時，若本回合收過 assistant 文字（`s_turn.replied`），把組裝完成的 `s_turn.text`（多則訊息以空白接合、上限 1024）交給 `muse_ui_history_push_reply()`。失敗回合不設 `replied`，錯誤字串不入歷史。
2. **資訊卡**：每次 `muse_ui_card_show()` 成功複製卡面後，自動把卡面各列（subtitle、title、big、rows、body）以換行接合成一筆（`passport_hist_record_card_locked`）。與最新一筆完全相同者去重（title+text 相同不重複存）。

每筆存：title（卡片標題，≤64B；回覆為空）＋扁平 text（≤319B，UTF-8 安全截斷）。回覆原始文字未经 `muse_text_to_caption` 折字，markdown 記號原樣保留。

### 狀態機

```text
閒置 ──UP──▶ 瀏覽(新) ──UP──▶ 瀏覽(舊一筆) ──UP──▶ … ──UP(已在最舊)──▶ 停住不動
瀏覽 ──DOWN(aux)──▶ 新一筆 ──DOWN(aux)──▶ … ──DOWN(aux)(已在最新)──▶ 退出瀏覽回狀態畫面（該次按壓用掉，不開選單）
瀏覽 ──talk(新回合) / 開選單 / 新卡或新回覆到來 / 20 秒無按鍵──▶ 退出瀏覽
未瀏覽 ──DOWN(aux)──▶ 開選單（原語意不變）
```

- **邊界擇一並定案**：UP 到最舊一筆後再按 = **停住**（畫面不動、只續期 20 秒逾時計時），不繞回最新。要往回走用 DOWN(aux)。
- DOWN(aux) 在最新一筆再按 = 退出瀏覽（該次按壓消耗，不開選單）；之後再按才開選單。
- 瀏覽中每按一次方向鍵，20 秒逾時重新計時；逾時自動回狀態畫面。
- 瀏覽畫面沿用資訊卡外框：subtitle 列顯示 `n/總數 · Muse 回覆|資訊卡`，title 顯示該筆標題（回覆無標題則隱藏），body 顯示扁平文字。
- 睡眠中按 UP 只喚醒螢幕（`keyboard_buttons` 既有行為先喚醒並 return），不進瀏覽；下一次按才進瀏覽。

## 記憶體帳（實測迭代，bytes）

開機 heap 主區（`heap_init` RAM region）：FIX7 版 122 KiB。1.3 KB 級的常駐新增在此板已足以壓垮 session（見下），故所有新增文字 RAM 都避開 BSS 與 DMA bank：

| 項目 | 存放 | 大小 | 常駐 |
|---|---|---|---|
| 卡面副本＋歷史 4 筆＋render scratch＋字型複本 | 一塊 retention-bank heap（`s_parena`，`muse_ui_start` 一次配置，`MALLOC_CAP_8BIT\|MALLOC_CAP_RETENTION`） | ~3.6 KB | 是（retention bank） |
| 卡片 LVGL 物件（容器＋4 label）＋文字 | 建於首次顯示、隱藏時刪除（`lv_obj_del`） | 顯示中 ~1.5 KB，隱藏 0 | 否 |
| handler 暫存卡（calloc `muse_ui_card_t`） | heap，`queue_result` 前 free | ~1.1 KB 瞬時 | 否 |
| noise_ctrl task stack 新增 | handler 本地變數（指標陣列等）＜200 B | — | 12 KB stack 本有 ~7 KB free |
| register 宣告 | flash 字串＋register JSON | 3212 B（FIX7 1716，+1496） | register 預算 8192 內 |

實測三迭（每迭建置→刷機→閒置 80 秒，log 在 boss-desk `out/muse-recon-2026-12-10/gadget-flash/debug-20261211/`）：

1. **BSS 版**（歷史 6×512＋卡面 BSS，~5.6 KB）：heap 主區 122→117 KiB，`alloc(4437)` TLS 握手失敗、session 永遠起不來（`serial-fix8-idle-*`）。
2. **縮小 BSS 版**（歷史 4×320＋卡面 ~1.0 KB，~2.7 KB）：session 起來，但 `link.register held: DMA free 16272 < 16384`，註冊被門檻擋下（`serial-fix8b-*`）。
3. **現行版**：retention arena＋物件延遲建立/隱藏刪除。閒置通過：`sent link.register (3212 bytes)`、`link.register acked`、無 `alloc failed`/`CAN'T`，heartbeat `int=26K/7K ret=16K/7K dma=21K/7K`（FIX7 基線 `30K/12K, 19K/12K, 24K/12K`；`muse: ready` free 30464 vs FIX7 34136）。存活閘門（握手 4437、註冊 DMA 16384）皆過。

回合中 `turn heap` 探針（`largest8`）尚未實測：以序列埠 console 注入 bench talk（`key=talk,MS`）三試皆未達解析器（USB CDC 路徑），故回合量測待 Boss 實際語音回合（主 session 監聽 log）。設計上新功能在回合進行中（turn 期間無卡片顯示需求）不配置 heap：歷史寫入只複製進已配置的 arena，卡片物件在 LISTENING 即刪除。判讀門檻：回合 `largest8` 應 ≥ 8,365（第一筆入站 TLS record 配置）且無 `alloc(8365) failed`/`CAN'T KEEP UP`；若低於此，arena 再縮（歷史 text 320→256、scratch 768→512 可再省 ~0.5 KB）。

signed bin 仍 3,674,112 bytes（槽位餘量 389,120 不變），partition-table 與基線 identical（建置未動）。

## 註冊表與 patch 形態

- handler 與註冊在 `passport_hooks.inc`（`passport.show_card` 一列註冊），UI 渲染在 `muse_ui.c/.h`（`muse_ui_card_show/hide`、`muse_ui_history_*`，`CONFIG_MUSE_BOARD_AI_PASSPORT` 守衛），按鍵鉤在 `muse_input.c`（UP 分支＋aux 瀏覽攔截），回覆記錄鉤在 `muse_chat_link.c` `end_turn()`。WG1200 notify 及其它板別不動。
- Patch 單包 `0011-passport-show-card-history-ai-passport.patch`（5 檔 +832 行）：兩功能共用 `muse_ui.c/.h` 同幾段程式，拆包需切 hunk 且中間版不可獨立建置，故合併一包；與 0001–0010 正交（檔案面：`muse_ui.c/.h`、`muse_input.c` 為 0001–0010 未觸碰，`muse_chat_link.c`/`passport_hooks.inc` 接續其上）。乾淨 `799c86f` 依序 apply 0001–0011 後 8 個受影響檔案與建置 tree `cmp` identical。
- 文件落點選擇：新寫本文（`docs/show-card.md`）而非補進 `hook-architecture.md`——該文是掛接層總綱（§4 checklist 通用），卡片契約＋歷史狀態機＋三迭記憶體證據屬功能規格，獨立成文並回指 §4。
