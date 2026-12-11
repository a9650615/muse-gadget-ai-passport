# FIX11：語音 CAN'T KEEP UP 退化修復（patch 0014，2026-12-11）

範圍：patch `0014-voice-stage-retention-chunk-ai-passport.patch`（接續 0001–0013，只動 `esp32/components/muse/muse_chat_link.c` 兩處）。板上現行韌體 bin SHA-256 `6fa296168aa438807600d5a25364d750e2aaf28812fc0a63aa14064a224c8e6c`（3,674,112 bytes；同源首次建置 `6ec5c0e9…` 只差內嵌 compile time，idle 驗證在該版跑、harness 全跑的重建刷機版即此 SHA）。**語音回合未驗**：本輪無 Boss 按鍵，§6 是給 Boss 驗收的操作卡與判讀標準，不要把本檔讀成「語音已修好」。

證據 log 都在 boss-desk `out/muse-recon-2026-12-10/gadget-flash/debug-20261211/`：`serial9-raw.log`、`serial12-raw.log`（歷史失敗回合）、`serial13/14-raw.log`（0011/0013 era 閒置）、`serial-fix11-idle-redacted.log`、`serial-fix11-drive*.log`、`build-fix11.log`、`flash-fix11.log`、`drive-fix11-*-stdout.log`。本檔與上述 log 全文 `mgst_` 計數皆 0。

## §1 供需數學：失敗不是頻寬不夠，是發送方自己的緩衝關上了泵的門

### 需求側

| 項目 | 值 | 出處 |
|---|---|---|
| 上傳格式 | mono PCM 16 kHz × 16 bit = 32,000 B/s（I2S slot 是 2ch，但 `muse_audio_read` 給 voice task 的是 mono 混音幀） | `muse_audio.h:31-32`（RATE 16000、CHUNK 320 幀 = 20 ms）；`muse_chat_link.c` MIC_RATE 16000 |
| stage 一段 | 修前 1536 B PCM = 48 ms 音訊 → base64 2048 B；修後（0014）768 B = 24 ms → 1024 B | `muse_chat_link.c:55-60` STAGE_BYTES |
| 線上需求 | base64 後 42,667 B/s；每 48 ms（修後 24 ms）必須排入一筆 body op（+pre-roll 360 ms 在開頭 burst 餵入，見下） | `send_stage()` `muse_chat_link.c:626` |
| pre-roll burst | 按鍵判定 HOLD_MS 250 ms 後，pre-roll 18 chunks（360 ms 音訊 = 3840 B PCM = 5120 B base64）在 low-mem 以每 6 chunks（120 ms）一 burst 餵入，第一 burst 就瞬間要排 2.5 段，沒有 48 ms real-time 緩衝可用 | `muse_voice.c` PRE_CHUNKS 18（passport）、PRE_BURST_CHUNKS 6、MUSE_LOW_MEM=1（無 SPIRAM） |
| 錄音路徑 | 本板 `CONFIG_MUSE_HATCH` 未設定 → HOLD_NOTES=0、`s_rec` 恆 NULL → `take()` 同步直送 `muse_hatch_turn_audio()`，發送等待直接卡在錄音迴圈上，無落盤備援 | `muse_voice.c` take()/can_record() |

### 供給側（pump 吞吐由什麼決定）

- 發送方：`noise_ctrl_req_send(..., SEND_WAIT_MS=200)`（`muse_chat_link.c:68`，voice 路徑 head/stage/subscribe 全用此常數）。佇列上限 `REQ_QUEUE_BYTES=4096`（low-RAM，`noise_control.cpp:1487`）：等空間是**先等後配置複本**（0002 改），等不到在 200 ms 逾時回 false → `fail("CAN'T KEEP UP")`。
- 佇列只能吸收 4096 B = 2 段（修前）= **96 ms** 的需求。超過的緩衝靠的是「每段各有一次 200 ms 等待」在段與段之間爭取泵送時間。
- 泵：session task 每 loop turn 最多送一筆 op，門開時一筆 2048 B 的 TLS 寫入（envelope 限於 3072 B OUT_ENV scratch，record 約 2.1 KB、動態 TX buffer 約 2.4 KB）遠快於 48 ms/段的需求；佇列待送時 idle poll 被 0002 壓到 10 ms。三道門全過才送：
  1. DMA 總空餘：`free + queued ≥ NOISE_TX_DMA_RESERVE_BYTES (16×1024)`（reclaiming 計法，`noise_tunnel_internal.h:90`、`noise_control.cpp:1763`）
  2. DMA 最大連續塊 ≥ 2048
  3. low-RAM 時 `largest8 ≥ REQ_TLS_BLOCK=3840`（`noise_control.cpp:1497` = min(OUT_CONTENT_LEN 4096, OUT_ENV_SCRATCH 3072+256) + 512，0002 已從 4608 對齊下來）

### 決定性證據：24 行 held 全數只卡第一道門

把 serial9/12 全部 24 行 `request TX held` 代入三道門核算（`free+queued` 對 16384、`largest DMA` 對 2048、`largest8` 對 3840）：

- **24/24 行 gate3 過、gate2 過，只有 gate1 FAIL**。短缺中位數 ~995 B（最小 52 B、最大 4440 B），22/24 行短缺 ≤3600 B。
- 3600 B 正是發送方自己在錄音期間持有的內部 RAM：stage 1536 + chunk ~2064（`turn_begin` 以 plain `malloc` 配置，整段錄音不放）。加上佇列複本（gate1 已按 reclaiming 計回）、TLS TX buffer 週轉與其他 task  transient 配置，DMA free 從 idle ~24K 跌到 held 時的 10–14K，`free+queued` 差 16384 就差那 ~1K。
- 第 1 道門的死結形狀：泵不送 → 佇列複本不放 → 等待逾時；但門看的是 `free+queued`，複本本來就被計回，所以真正把總量壓下來的只有**不被計回的** stage/chunk 與 transient 配置。發送方等 200 ms 等的其實是別的 task 把 transient 配置放掉（TLS buffer 縮回、UI/lwIP 週轉），機率性重開。
- serial9 回合 1 的最後一刀（`serial9-raw.log:215`）：`queued 4096/4096, dma free/largest 6416/1024, largest8 3584` — 三道門全關時 stage/chunk/複本/TX buffer 已把最大洞切到 1024/3584，等待必然逾時。

結論：**泵的穩態吞吐（>200 KB/s）遠高於需求（42.7 KB/s），臨界點是「任一段的 enqueue 等待 >200 ms」而非累積長度**。門一關就是整段 200 ms 歸零重來，沒有把門「等開」的保證。

### 臨界錄音長度（對照表）

| 情境 | 音訊長度 | 結果 |
|---|---|---|
| serial8（FIX2 紀錄，pre-0002 pump） | pre-roll burst 段（~0.36 s 音訊餵入中） | CAN'T KEEP UP（PTT down 後 ~521 ms） |
| serial9 回合 2、3 | 2.20 s、2.12 s | 上傳成功（回覆另以 REPLY TOO LONG 失敗，與上傳無關） |
| serial9 回合 1 | 2.44 s（~50 段） | 前面多段 held 後等到，最後一段三道門全關逾時 CAN'T KEEP UP |
| serial12 回合 1 | 1.38 s | 成功上傳＋回覆 |
| serial12 回合 3、4 | 3.10 s、3.14 s | 上傳完成後 RX `alloc(8365)` 失敗 LOST CONNECTION（FIX5 已以 0006 free-before-reply 處理其留洞問題） |

所以「錄多久必然失敗」沒有單一數字，答案分兩層：**按鍵當下 gate1 已關（例如上一回合後 heap 碎片化），pre-roll burst 的第一個等待（~0.36 s 音訊）就必失敗；gate1 在邊緣開關時，失敗點落在 2.2–2.5 s 這個經驗臨界帶**（2.20 s 成功過、2.44 s 失敗過）。修法目標不是把臨界拉長，而是讓 gate1 不再被發送方自己的 stage/chunk 關上（§3）。

## §2 回歸判定：0013 不是元兇，0011 小幅惡化過，0013 其實有幫忙

三段時間用 `link.register` 大小釘住（787 B = 0001–0007 era、3212 B = 0011 起含 show_card 宣告）：

1. **既有失敗（主因，發生在 0011/0013 之前）**：serial9/12 的 register 是 787 B，韌體還沒有 0011 arena 也沒有 0013 settle，CAN'T KEEP UP 與 TX held 已經在發生（serial9:215、serial12 多行）。根因就是 §1 的 gate1 自我關閉，與 0011/0013 無關。這是「原本就間歇失敗」的部分，佔本次體感的大頭。
2. **0011 arena 的小幅惡化（其窗口內）**：0011 新增 retention arena（卡片副本＋4 筆歷史＋scratch＋字型副本，開機一次配）。serial13（0011 era）idle `dma=21K/7K int=26K/7K`，對照 FIX7（pre-0011）`int=30K/12K`：最大洞從 12K 級掉到 7K 級。arena 在 retention bank、本意不碰 DMA 門，但開機中段切走一塊改變了 heap 佈局與碎片化，閒置最大洞實測變小。0011 窗口內的語音回合面對的是更小的洞——這一段是真的惡化，但量級是「洞變小」而非新失敗模式。
3. **0013 對語音路徑：settle 只在文字回合、記憶體是淨幫助**：
   - `TEXT_SEND_SETTLE_MS 500`（`muse_chat_link.c:990`）與 subscribe 前 2500 ms（`:1091`）只出現在 `text_turn_task`/`text_send_escaped`，voice 的 `send_stage()`（`:626`）直接呼叫 `muse_link_req_send(..., SEND_WAIT_MS)`，全檔 grep 無第二個 settle 進入音訊 chunk。subscribe 最後開也是文字回合的順序（voice 本來就在 `turn_end` 才 subscribe，既有行為）。
   - `TEXT_MAX 1024→512` 縮的是四個 `row_t` 的 BSS 與 `s_turn.text`，**放大** heap 洞（FIX10 的目的）；它不會壓縮 voice stage——stage 是 `malloc` 的堆積配置，與 BSS 是同一池的競爭關係，BSS 變小只會讓洞變大。代價在回覆文字/歷史的截斷上限（512），不在上傳。
   - arena 再縮（歷史 320→160、日卡欄位與 scratch Trim，FIX10）同理是把 retention 佔用還回去。實測 serial14（0013 era）idle `dma=25K/15K int=30K/15K`，最大洞 7K→15K，是三段裡最好的一段。
   - 所以「0013 之後更容易失敗」在程式碼與 idle 數字上不成立為回歸。Boss 這次的體感放大成因是**連續按壓的抽樣**：每回合在 2–3 s 臨界帶本來就是機率事件（serial9 三回合 1 失敗、serial12 三回合上傳後失敗 2 次），以前按得少沒撞上，這次連按就撞上了。0011 窗口的惡化（12K→7K 最大洞）在 0013 已被 Trim 追回還倒賺，但 burst 中的 gate1 核算（§1）顯示 25K idle 在 burst 後仍會跨破 16K 門檻——有幫忙，但沒跨過臨界，這點與 Boss「還是不行」一致。

**判定一句話**：不是 0013 回歸；是 0002 以來就存在的 gate1 自我關閉（佔絕大部分），0011 期間因 arena 佈局再惡化一截，0013 追回了閒置水位但沒修到 burst 中的自關閉機制，連續按壓把既有機率失敗放大成體感退化。

## §3 修法（patch 0014）：發送方緩衝退出 DMA 門的帳本，chunk 減半

只動 `muse_chat_link.c`，passport 板限定（其他板維持原碼）：

1. **stage/chunk 改 retention bank 配置**（`muse_chat_link.c:885-910`，`turn_begin`）：`heap_caps_malloc(..., MALLOC_CAP_8BIT | MALLOC_CAP_RETENTION)`，配不到才 fallback plain `malloc`（行為退回修前，不會整回合失敗）。理由與先例：0013 的文字回合 stack 已經用同一招解掉「6K 內部 stack 把 DMA free 壓破 16K 門」的同型問題（FIX10 試跑 1），arena 也在 retention。stage/chunk 無 DMA engine 觸碰（base64 是 CPU 運算、`req_send` 會再複製一份到自己的複本），retention SRAM 可安全 CPU 存取；`free()` 對 heap_caps 配置同樣有效，既有 free 路徑（`turn_end`/`end_turn`）不需改。
2. **STAGE_BYTES 1536→768（passport）**（`:55-59`）：chunk 2048→1024 B base64、每段 48 ms→24 ms。佇列複本與單筆 TLS record/TX buffer 同步減半（TX buffer 約 2.4 KB→約 1.4 KB transient），sender 在等待時對最大洞的切割減半；stage+chunk 總佔用 3600→~1803 B。

效果核算（gate1）：修前 held 行短缺中位數 ~995 B、22/24 行 ≤3600 B。stage/chunk 退出內部 heap 後，錄音期間 DMA free 直接回升 ~3600 B（修前配置量），22/24 行的短缺被覆蓋且有餘裕；剩下兩行（4140、4440 B，當時 heap 已碎片化、turn begin largest8 只剩 4608）要靠 chunk 減半後複本/TX transient 減少與 gate 重開的機率——這是殘餘風險，§6 的驗收標準就是為它設的連續三回合（不是靠拉長等待硬撐）。

**刻意不做的**：不拉長 `SEND_WAIT_MS`（維持 200 ms）。門開時泵一個 loop turn 就能送一筆、poll 上限 10 ms，200 ms 已是 20 倍餘裕；修前逾時發生在門被自己的緩衝關著的死結，不是等待預算太短。拉長等待只是讓死結繼續關著等更久，症狀 patch。也不降 16K 門檻（那是 TLS 寫入 burst 餘裕，動它影響 tunnel/control 全部路徑）、不放大佇列、不動 TLS 設定。

RAM 帳：常駐 RAM 不增反降——stage/chunk 改在 retention 且總量 3600→1803；無新增 BSS/常駐配置；schema/history 上限**未再壓縮**（歷史仍 160 B/筆×4、卡片欄位維持 FIX10 值、TEXT_MAX 維持 512），本 patch 不欠任何文字路徑的帳。wire overhead：op 數倍增使 per-op TLS/Noise overhead 約從 ~7 KB/s 增到 ~14 KB/s，對 Wi-Fi 吞吐可忽略；泵多一倍 loop turn（24 ms 一段 vs 10 ms poll）也可忽略。

## §4 建置、刷機、idle 驗證

- 建置 exit 0（`build-fix11.log`，全文 `mgst_` = 0）。首次建置 SHA `6ec5c0e9…`；harness 全跑時重建一次（同源碼，compile time 變化）SHA `6fa29616…` 即板上現行版，副本 `muse-gadget-fix11-6fa29616.bin` 存本目錄，大小 3,674,112 bytes 不變。
- 刷機 exit 0 未 erase（`flash-fix11.log`）：腳本內建備份複驗通過（`375205e7…`），四分區 Hash verified，配對保留（開機 `found provisioned creds in NVS, reconnecting (first: CHT8506)`、`setup=done`）。
- idle 90 秒（`serial-fix11-idle-redacted.log`，韌體 `6ec5c0e9`）：`link.register acked` ×1（3212 B）、heartbeat 穩定 `int=30-31K/15K ret=18K/15K dma=25K/15K`（與 serial14 基線同級，stage/chunk 只在回合中配置，idle 不動）、`request TX held` = 0、CAN'T = 0、`turn failed` = 0、`alloc(8365)` 失敗 = 0。

## §5 harness：文字/卡片/歷史路徑無退化（附機率性flake紀錄）

`scripts/debug-drive.py` 全跑一條龍（build＋flash＋注入），證據 `serial-fix11-drive.log` 與 `drive-fix11-stdout.log`：build PASS、flash PASS、register PASS、card shown PASS、hist stored PASS、ask started PASS、ask→invoke FAIL、ask→shown FAIL、ask→reply FAIL、up shows PASS、history card entry PASS、down PASS。ask 段失敗點是已知的機率性 `alloc(8365) failed`（`serial-fix11-drive.log:220`，text-upload-done 後 490 ms，hole 13312）→ session 斷 → LOST CONNECTION；同型競態在 FIX10 有前例（drive1/drive2 失敗後 drive4 才全過）。

只跑注入重試兩次（韌體未變、不刷機）：第 2 跑 invoke/shown PASS、reply FAIL（同樣 `alloc(8365)` 在 shown 後 ~520 ms，hole 12800）；第 3 跑（`serial-fix11-drive3.log`）**10/10 inject 全 PASS exit 0**（該開機 hole 14848，invoke/shown/reply stored 全到）。三跑的 hole 在 12800–14848 間開機變異，失敗與通過只差開機碎片化狀態；0014 未改任何文字路徑配置（stage/chunk 只在 voice `turn_begin` 配置，text turn 不執行該碼），故判為既有機率競態、非本 patch 回歸。底線判讀：12 項（含 build/flash）在此韌體上都實際 PASS 過，inject 段在乾淨的一跑裡 10/10。

## §6 給 Boss 的語音驗收操作卡（主 session 監聽 log 時用）

前置：板子已在 0014 韌體（`6fa29616…`）、USB 插著、已配對。主 session 開 serial 監聽（例如 `scripts/capture.py /dev/ttyACM0 300` 雙寫 raw+redacted）。

1. 按住 talk 鍵講一句 2–3 秒的話（例如「你好，請回我一句話」），放開等回覆出現，按大約每回合 15 秒間隔重複，**連續 3 個回合**。
2. 判讀（全過才算）：① 三回合都出現 `recorded ~2–3s` 且最終有 `reply after` 或正常回覆（不是只看「有送出」）；② **零** `CAN'T KEEP UP`、零 `send timed out`、零 `LOST CONNECTION`；③ `request TX held` 警告可以出現（門短暫關閉是正常探針），但不能接在 `turn failed` 前面超過一次——理想是 held 行的 `free+queued` 多在 16384 以上、或短缺快速消失；④ 每回合 `turn heap begin` 的 `largest8` ≥ 10240（修前健康回合是 10240、碎片化回合掉到 4608），`turn heap upload-done/end` 的 largest8 ≥ 8365（第一筆回覆 TLS record 的需求）且三回合不一路遞減；⑤ 沒有 `alloc(8365 bytes) failed`。
3. 記錄每回合的錄音秒數（`recorded Xs` 行）與上面四個 log 行，失敗的回合把 raw log 行號留給主 session。
4. 若三回合全過：語音上傳路徑以 0014 驗收，0014 可隨 0001–0013 一起 commit（主 session 決定時機）。若仍失敗，把失敗回合的 held/timed out 行與 `turn heap` 三行對照 §1 的三道門核算——若 gate1 還在關，看 `free+queued` 短缺是否已小於 ~500 B（那是 retention fallback 或其他 transient 的問題），不要直接叫主 session 把 SEND_WAIT_MS 拉長。

## §7 Patch 與未驗缺口

- `patches/0014-voice-stage-retention-chunk-ai-passport.patch`（2583 B，SHA-256 `c7b8e96f…488a0`）：只動 `muse_chat_link.c` 兩 hunk，passport 限定，其他板走原路徑。
- 乾淨樹驗證 ✅：新 clone 在 `799c86f` 依序 `git apply --check`＋apply 0001–0014 全過；與建置工作樹逐檔 `cmp` 共 16 個受影響檔案全部 identical。未 commit（工作樹維持未提交狀態，留主 session 與語音驗收一起處理）。
- 未驗：語音三回合（§6）、retention 配不到時的 fallback 路徑（程式碼上是 plain malloc 退回修前行為，未實機觸發）、>3 秒長回合（MAX_SECS 15 s 內理論上已不受 gate1 自關閉限制，但未測）。
