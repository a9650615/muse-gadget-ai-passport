# 回覆選項 widget 原生顯示支援（2026-12-11，patch 0015）

範圍：patch `0015-reply-widget-native-display-ai-passport.patch`（接續 0001–0014）。
動到的檔案只有 5 個：`muse_chat_link.c`、`muse_chat.h`、`muse_ui.c`、`muse_ui.h`、
`muse_ble.c`。板上現行韌體 bin SHA-256
`3cccb1454c65d90e31db6e35f4d007e268af5d3adebf99e243f89a82eb0ec487`
（3,674,112 bytes，與 0014 同大小，槽位餘量不變）。副本
`muse-gadget-fix13-widget-3cccb145.bin` 在 boss-desk debug 目錄。
實機證據：`serial-fix13-widget.log`、`build-fix13-widget.log`、
`flash-fix13-widget.log`（同目錄，全文 `mgst_` 計數皆 0）。

## 為什麼不用打雲端就知道 payload 長什麼樣

原生卡片（App 的選項 widget）的 wire 形狀不用逆向實測：PSRAM 版的
`muse_options_json.c` 就是伺服器契約的現成讀者。欄位如下：

- 回覆 payload 的 `widgets` 陣列，元素 `{kind:"option", widget_id/id, title?,
  data:{title?, options:[字串...], option_actions?}, state?}`。
- 問題文字候選順序：widget.title → data.title → payload.display_text →
  payload.payload.content → payload.content，並清掉正文裡的
  `[[hatch_widget:...]]` 標記。
- 正文串流（delta.text_append）裡的 `[[hatch_widget:<id>]]` 是不可見 span，
  PSRAM 版在 append_text 用狀態機整段跳過，標記本身不進 caption。
- 同一訊息多個 widget 時，上游只 publish 最後一個有效的 option widget。

Link 版（Passport）原來三者皆無：`parse_row` 只抓
`display_text`/`content`/`text` 與 id/seq/event，其餘欄位 skip 掉；
widget 標記會原樣漏進 caption 與上鍵歷史。patch 0015 補的正是這一層。

## 行為（只顯示，不送出）

1. **標記清理**：delta appends 經 `text_append_clean` 的跨 chunk 狀態機
   （`s_wm_in`/`s_wm_prev_bracket`/`s_wm_prefix`，rx_lock 保護，message_start
   或換訊息時 reset）過濾，標記跨 append 切半也不漏；done/full row 用
   `strip_widget_markers` 整段去除（未閉合 span 在標記起點切斷，與上游
   remove_widget_marker 一致）。title 與每個 label 在擷取時同樣清理。
2. **擷取**：`parse_row` 新增 `widgets` 分支呼叫 `parse_widgets`，只認
   `kind:"option"` 且至少一個字串選項的元素；title 取 widget.title 優先、
   data.title 次之（上游的 display_text/content 候選順位由顯示時的 fallback
   蓋：widget 無 title 時用回覆文字當卡片標題）。最後一個有效 widget 蓋掉
   先前的（上游 publish 語意）。擷取即 log 一行
   `widget captured: options=<kept>/<total> title=<清理後前綴>` —— 這行
   就是零額外雲端呼叫的攔截證據：真實回覆帶 widget 時它會出現在 log。
3. **顯示**：回覆 row 在 voice task 的 `on_row` 處理完文字後呼叫
   `muse_ui_card_show_pending_widget(r->text)`，把擷取到的 widget 用既有
   `muse_ui_card_show` 同一骨架顯示（title + 最多 4 列選項，duration 0：
   等待回答語意，talk/選單/新卡關閉；與上游未回答問題不自動消失一致）。
   歷史順序與 0013 ask 相同：卡先入環、回覆文字後入環。
   顯示 log：`widget card shown options=<kept> total=<total> title=<前綴>`。

## 本機除錯注入（零雲端回合）

`passport.widget=<payload json>`（patch 0015 加入 0012 的 wired-only 家族，
`report()` 遮蔽、未知來源 fail-closed）：把一包 payload JSON 直接餵進同一支
`parse_row` scanner（`muse_hatch_widget_inject`，取 rx_lock 重用 s_row），
擷取後呼叫與 `on_row` 相同的顯示函式。驗的是 scanner→擷取→渲染→歷史，
不驗 turn correlation（related/ACK 那些仍由真實回合走）。console 行緩衝
約 1 KB，payload 以此為上限。

驗證腳本：`scripts/widget-drive.py`（三案例：含標記的 option widget、
非 option 拒絕、無 title 時 fallback）。零雲端回合：不跑 passport.ask、
不跑語音回合，`debug-drive.py` 這次刻意不跑（它內含 ask 步驟）。

## 記憶體帳

- 新增常駐 RAM 只在 muse_ui 的 retention arena：widget slot
  （title 49 + 4×65 labels + 3 個小欄位 ≈ 315 B）。**零新增 BSS**、零新增
  DMA 配置。`parse_widgets` 的暫存是 RX 路徑上的 stack（kind/title/labels
  約 450 B；PSRAM 版同類暫存是 1.5 KB 級的 stack 結構，先例在案）。
- `muse_ui_card_show` 的 commit 尾段抽成 `passport_card_commit_locked`
  與 widget 顯示共用，行為不變。
- 實測 idle（刷機後驗證 log）：heartbeat `int=29K/15K ret=18K/15K
  dma=23K/15K`，與 0014 基線（`dma=25K/15K`）同級，最大洞仍 15K，無
  `alloc(...) failed`、無 register held。arena 由 18K retention 池切出 315 B。

## 明確未做的部分

- **選項送出未做**：按鍵選一個選項後把答案送回 Muse（上游的
  muse_options_chat_body：chat/stream + options_widget metadata）需要按鍵
  UX 設計與至少一次雲端驗證（花 token），Boss 未點頭前不做。現在選項卡
  純顯示，talk 鍵開始新回合即關閉它。
- `widget.state_updated` 事件（App 端已選）未接；`data` 為 JSON 字串編碼
  （上游 object() 相容式）未解；超過 4 個選項只顯示前 4（log 的 total 記
  實際數）；`option_actions` 含 URL 動作的 widget 在上游被拒絕，本 patch
  只看 kind 與 options，不檢查 actions，純顯示情景下無送出風險。
- 真實帶 widget 的回覆尚未實測：下一次 Boss 正常語音/文字回合若模型送出
  option widget，log 會留下 `widget captured`/`widget card shown` 兩行
  作為證據，不需要為了驗證它專門多打回合。

## 驗證結果（serial-fix13-widget.log，8/8 PASS）

1. register acked（3212 B 宣告，含既有掛件不變）。
2. 案例 1：option widget（title 與 display_text 皆含 `[[hatch_widget:w1]]`）
   → `widget captured: options=3/3 title=要帶傘嗎？`（標記已清）、
   `widget card shown options=3 total=3 title=要帶傘嗎？`、
   `cmd passport.widget -> ok: widget card shown`。
3. 案例 2：kind=image → `cmd passport.widget -> error: widget inject
   failed: no valid option widget`，無新卡顯示行。
4. 案例 3：無 title 的 option widget → 卡面標題 fallback 為 display_text
   「午餐吃什麼？」，2 選項顯示。
5. 第一跑案例 3 FAIL 是驗證腳本的 wait 撞舊字串（案例 1 的同名 cmd 行），
   非韌體問題；修腳本 offset 後第二跑全過，失敗跑的 log 被第二跑覆寫，
   此節如實記錄。韌體未因該 FAIL 改動。

## Patch 形態

- `patches/0015-reply-widget-native-display-ai-passport.patch`
  （21501 B，SHA-256 `2017a8e4…47b55ef`）：5 檔 +310/−5。
- 乾淨樹驗證 ✅：新 clone 在 `799c86f` 依序 apply 0001–0015 全過；
  5 個受影響檔案與建置工作樹 `cmp` identical。
- 附帶：`scripts/widget-drive.py` 進專案（本機驗證腳本，log 預設落
  `<proj>/logs/`，可用 `WIDGET_CHECK_LOG` 覆寫）。
