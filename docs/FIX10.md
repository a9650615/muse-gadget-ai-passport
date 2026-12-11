# FIX10：板子自發回合觸發＋實體 debug 一條龍＋模擬器評估（2026-12-11）

範圍：patch `0013-passport-ask-text-turn-ai-passport.patch`（接續 0001–0012）＋`scripts/debug-drive.py` 等純腳本/文件（不入 patch）。最終韌體 bin SHA-256 `5a5d3f65ed6b37c23d0be7e3a1d5a5247ed1d1aee7fa120a76bf5eb996caa1e8`，大小仍 3,674,112 bytes。契約主文件是 `docs/show-card.md` 的「板子自發回合觸發：passport.ask」節，本檔是時間線與評估紀錄；debug 流程以 `docs/debug-workflow.md` 為主文件。

證據 log 都在 boss-desk `out/muse-recon-2026-12-10/gadget-flash/debug-20261211/`（`serial-fix10-*.log`、`serial-fix10-drive*.log`、`serial-fix10-qemu.log`）。

## §1 自發回合迴圈

目標：不用 Boss 在手機 App 打字，讓板子自己發起一則文字回合，Muse 呼叫 `passport.show_card` 顯示天氣範例卡，並用 `passport.up` 驗歷史。

### 路徑查證（先講結論）

- 本板 `CONFIG_MUSE_HATCH` 未設定 → 編入的是 `muse_chat_link.c`，不是 `muse_chat_session.cpp`（`components/muse/CMakeLists.txt` else 分支）。session 版的 `muse_hatch_text_turn`（`muse_chat_session.cpp:3630`，走自己的連線＋5×64KB scratch）本板不存在也跑不了。
- 序列埠既有 `chat=`/`chat+=` 在 `#if CONFIG_MUSE_HATCH`（`muse_input.c:1938`）內，本板被編譯排除（回 `THIS BOARD CAN'T CHAT OVER SERIAL`）。
- `muse_ble` 的 `run_command` 全表（`muse_ble.c:287` 起）無任何 chat/text/ask 類指令可達文字回合。
- **接法**：在 `muse_chat_link.c` 補 link 版 `muse_hatch_text_turn`——typed JSON（形狀同 session 版 `send_chat`：`{node_id, message, output_modality:"text"}`）走語音回合既有的 Home Link `/chat/stream`＋subscribe＋`pump`/`on_ack`/`on_row` 機器；`muse_ble.c` 加 wired-only 的 `passport.ask=<text>` 分派（同 0012 閘門與遮蔽慣例）。

### 試跑時間線（斷點逐次歸因）

| 跑 | log | 結果 | 斷點與修法 |
|---|---|---|---|
| 1 | `serial-fix10-ask.log` | `CAN'T REACH MUSE` | text task stack 用內部 DMA heap 6144B → DMA free 跌破 TX 閘 16384（`request TX held`）。改 retention bank stack |
| 2 | `serial-fix10-ask2.log` | `alloc(8365) failed` → session 斷 | stack 改 retention 後 TX 通，但閒置最大洞只有 7424 < 8365（RX 逐 record 分配，見下）。縮 arena 第一輪（card 欄位、歷史 320→224、scratch 768→384） |
| 3 | `serial-fix10-ask3.log` | 同上（洞 9216 仍失敗） | 洞 >8365 仍失敗：RX 分配與 TX/副本同洞競爭。TEXT_MAX 1024→768、arena 再縮（歷史→192、scratch→256、card 再縮） |
| 4 | `serial-fix10-ask4.log` | 同上（洞 11264 仍失敗） | 每筆 send 前 settle 500ms（全部送出再等） |
| 5 | `serial-fix10-ask5.log` | 同上 | settle 改到「每筆 req_send 之前」（含 pieces 內部 flush） |
| 6 | `serial-fix10-ask6.log` | **全通**（clean boot） | subscribe-first＋全程 settle。invoke→shown(big=1 rows=1 dur=30)→reply→stored |
| drive 1 | `serial-fix10-drive.log` | ask 段失敗、其餘 PASS | 前置 debug 卡還在屏上，洞只剩 9728 → RX 分配再失敗。改順序：先上傳 body、subscribe 最後開（照語音回合 `turn_end` 的順序） |
| drive 2 | `serial-fix10-drive2.log` | invoke/shown PASS、reply FAIL | ACK 與 subscribe 回應被 server 合成一批 8192 record，RX 分配與 TX 緩衝同洞相撞（洞 14336 仍失敗）。subscribe 前 settle 拉到 2500ms（ACK 先單獨到） |
| ask 7 | `serial-fix10-ask7.log` | invoke/shown PASS、reply FAIL | 模型在上傳途中就 invoke，卡片 LVGL 物件進駐後 subscribe 階段再撞洞。stack 4096→2560、TEXT_MAX 768→512、歷史 192→160、scratch 256→192（洞 11776→13824） |
| drive 4 | `serial-fix10-drive4.log` | **全段 PASS**（exit 0） | 最終韌體：card/hist/ask/up/down 全過 |
| ask 8 | `serial-fix10-ask8.log` | **全通**（clean boot） | 最終韌體主證據，順序見下 |

### 機制釐清（IDF v6.0.3 dynamic impl，查證後寫死）

- TX 緩衝固定 4437（`MBEDTLS_SSL_OUT_BUFFER_LEN` = 4096 content＋overhead，編譯期預處理實測）。
- RX 緩衝**依到達 record 長度逐筆分配**（`esp_mbedtls_add_rx_buffer`：peek header → `tx_buffer_len(in_msglen)`）；server 送 8192 tunnel 批次 → alloc 8365。client 已宣告 max_fragment 4096（`CONFIG_MBEDTLS_SSL_MAX_FRAGMENT_LENGTH=y`、min(IN,OUT)=4096）但實測 server 照送 8192，不遵守。
- replay 緩衝只在 BLE session 下啟用（`s_req_replay_on`，Wi-Fi 不開），故 Wi-Fi 路徑的同洞競爭只剩：TX 4437（寫完即放回 idle 小緩衝）、RX 8365、佇列副本、卡片 LVGL 物件、lwIP pbuf。
- 結論：不用改 session 的 TLS 設定（風險在整體連線），解法是「洞加大（13824）＋發送錯峰（settle＋subscribe 最後＋subscribe 前 2500ms）」。這同時也修了推定存在的同類問題：0011 之後語音回覆的第一個大批次同樣可能撞 7424 的洞（舊 log `serial12` 有 `alloc(8365) failed` 與成功回覆並存的記錄，屬機率性）。

### 最終證據（ask8，`serial-fix10-ask8.log`）

```text
cmd passport.ask -> ok: text turn started (449 bytes)
text turn holes: int8 largest 13824, ret largest 13824
turn heap text-upload-done: largest8 13824
invoke request: command=passport.show_card
passport hook: show_card shown big=1 rows=1 dur=30 trunc=0
reply after 1.80s: 已顯示完成
passport hist: reply stored dup=0 count=2
passport.up → show 1/2 card=0（最新＝回覆）、2/2 card=1（ask 卡）
```

模型行為驗證：ask 文字要求 big 白天列＋晚上列＋duration 30，log 的 `big=1 rows=1 dur=30 trunc=0` 與要求一致——模型照 register 的 rows schema（`{label,value,big}`）組了合法 payload，未出現型別被拒或自我勸說文字。

## §2 實體機 debug 流程腳本實跑紀錄

收斂後的流程與每步判讀見 `docs/debug-workflow.md`（主文件）。本節只記建立過程與實跑結果。

- `scripts/build.sh`/`flash.sh`：移除寫死的 boss-desk fallback 路徑，改「環境變數 → 專案 `.tools/`/`upstream/` 慣例（可 symlink）→ 錯誤訊息指明補法」，路徑一律 canonicalize；缺 SDK/IDF/tools/token 的訊息都附補法指令。flash 的備份 SHA 複驗原本就在腳本內嵌，保留並強化中止訊息。本機 `.tools/esp-idf-v6.0.3`、`.tools/.espressif`、`upstream/muse-gadget-sdk` 以 symlink 指向 boss-desk 調查目錄既有 clone（均在 `.gitignore` 內）。
- `scripts/debug-drive.py`（新）：建置（可跳）→刷機→序列擷取→依序注入 `passport.card`/`passport.hist`/`passport.ask`/`passport.up`×3/`passport.down`→逐項 `[PASS]/[FAIL]` 判讀，exit code 對應總結果。任意 cwd 可跑（路徑以腳本位置為錨），log 自動遮蔽 mgst_ 與三段注入文字。
- 實跑（韌體未變時 `--skip-build`，至少刷機→擷取→注入→判讀全段）：
  - drive 1（`serial-fix10-drive.log`）：ask 段 `alloc(8365)` 失敗（洞 9728），其餘 PASS（exit 1）— 促成 subscribe-last 改動。
  - drive 2（`serial-fix10-drive2.log`）：invoke/shown PASS、`reply stored` FAIL（ACK 批次撞洞，session 中斷後 invoke 仍從新 session 到達）— 促成 subscribe 前 2500ms settle。另修 judge 假陽性：`reply stored` 判讀改只看 ask 之後的 log 區間（hist 步驟同字串）。
  - drive 3（`serial-fix10-drive3.log`）：全 PASS（exit 0，中間版韌體）。
  - drive 4（`serial-fix10-drive4.log`）：最終韌體全 PASS（exit 0）。`shows=[1/4 card=0, 2/4 card=1, 3/4 card=0]`。

## §3 模擬器評估（Espressif QEMU）

結論先講：**這輪跑不通 app 層，不納入現行 debug 流程**；卡點在 bootloader 進 app 之前，不是韌體邏輯問題。實體機一條龍（§2）是主路。

### 可得性

- 系統 qemu（Fedora `qemu-system-riscv32` 10.2.2）**沒有 esp32c3 machine**（`-M help` 只有 virt/spike/sifive/opentitan）。
- Espressif fork 現成可得：`idf_tools.py install qemu-riscv32`（下載 16.8MB，`esp_develop_9.2.2_20260417`，GitHub espressif/qemu releases），1 分鐘裝好，`-M help` 有 `esp32c3`。成本低，不是阻礙。

### 實跑結果（證據 `serial-fix10-qemu.log`）

1. 合併 flash 映像（bootloader＋partition＋ota_data＋app，補齊 8MB，`esptool --chip esp32c3 merge-bin`）以 `-M esp32c3 -drive if=mtd,format=raw,file=… -serial file:…` 開機：ROM 正常印（`ESP-ROM:esp32c3-api1-20210207`、`SPI_FAST_FLASH_BOOT`、載入 bootloader 三段、entry `0x403cbf1a`），隨即 `rst:0xc (RTC_SW_CPU_RST)` 無限重置迴圈，bootloader 自身 log 一行都沒出來。判定：卡在 bootloader 進 app 之前（flash 讀取/設定路徑與 QEMU SPI 模型不合等，細節未深挖，已在時間盒內）。
2. `-kernel muse-gadget.elf` 直載：`Loading kernel at address 0x403807dc` 後 15 秒零輸出（app 早期初始化未達 UART log，或已靜默卡住；韌體 console 走 USB CDC、QEMU 無對應裝置，無法再往下分）。

### 周邊覆蓋（逐項）

| 周邊 | QEMU esp32c3 狀態 | 對本韌體的意義 |
|---|---|---|
| SPI flash | 可跑（ROM 載入 bootloader 段已有證據） | 開機前段可觀察；bootloader 迴圈卡點在此 |
| UART0 | 可跑（`-serial file:` 有 ROM log；`-serial stdio` 在此環境無輸出） | 只能看 ROM/bootloader log，看不到 app（app console 是 USB CDC） |
| SPI（ST7789 顯示） | 模型存在但**未驗證**（韌體沒走到顯示初始化） | 就算進 app，畫面要另想擷取方式 |
| I2S/codec（音訊） | 未驗證（同上，沒走到 `muse_audio_init`） | 爆音/增益等真實問題本來也測不到 |
| BLE | 不可跑（QEMU esp32c3 無 BLE 控制器模型） | 配對、BLE CMD 寫入測不到 |
| Wi-Fi | 不可跑（無 Wi-Fi 模型） | app 初始化過不了無線段；`link.register`、session、OTA 下載全部測不到 |
| USB CDC console | 不可跑（無 USB-JTAG/OTG CDC 對應） | `passport.*` 序列指令在 QEMU 無入口 |
| GPIO 按鍵 | 近似（GPIO 本體有模型，但板子按鍵矩陣/電源鍵路徑未驗證） | 即使進 app，按鍵路徑也只是近似 |

### 值不值得納入

- 現況：**不值得**。要進 app 先得解 bootloader 重置迴圈（QEMU SPI 模型/映像配置），再解 USB console 與無線缺位——這是另開一條 QEMU 移植線，不是「順手」等級。
- 就算通了，能測的也只有開機順序與純邏輯（card parse、history 環）；測不到的正是這輪真正的風險區（session 分配競爭、Wi-Fi/BLE/USB、真實顯示）。
- SDK 內 `esp32/simulator/` 是桌面 UI preview（在 host 編 `muse_ui.c` 預覽 Watcher 版面），不是本韌體的模擬，本輪未驗證它對 passport 卡片的覆蓋，不列為替代。
- 建議路徑：維持實體機一條龍（§2）為唯一 debug 主路；QEMU 只在將來有人專門做移植時再評估，屆時第一步就是解 bootloader 迴圈。
