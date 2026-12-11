# 實體機 debug 一條龍流程（2026-12-11，FIX10）

主路只有一條：改 patch → 建置 → 刷機 → 序列注入 → 判讀。不要再手工拼步驟、不要手動開多個 capture 視窗。契約細節在 `docs/show-card.md`，工具鏈路徑慣例在 `README.md`「工具鏈」節，FIX10 的試錯時間線在 `docs/FIX10.md` §1–§2。

## 流程圖（文字版）

```text
改 patch（patches/ 接續編號；SDK clone 在 upstream/muse-gadget-sdk 或 symlink）
   │
   ▼
scripts/build.sh            建置＋刷機前備份 SHA 複驗在 flash.sh 內嵌（不 erase，保留配對）
   │                          產出 esp32/build-muse-ai-passport/muse-gadget.bin（SHA 印出）
   ▼
scripts/debug-drive.py  ──  刷機 → 開序列埠（DTR 重置）→ 等 link.register acked
                              → passport.card → passport.hist → passport.ask
                              → passport.up ×3 → passport.down
                              → 逐項 [PASS]/[FAIL]，全過 exit 0
   │
   ▼
看 log 判讀（<proj>/logs/debug-<日期>/serial-debug-drive.log，預設）
   └─ FAIL 時按下方「斷點分類表」定位是韌體路徑、模型行為還是環境問題
```

## 指令

從任意工作目錄執行（腳本以自身位置為錨）：

```bash
# 完整跑：建置＋刷機＋注入判讀
/path/to/muse-gadget-ai-passport/scripts/debug-drive.py

# 韌體未變（同一 bin）：跳過建置，只刷機＋注入判讀
/path/to/muse-gadget-ai-passport/scripts/debug-drive.py --skip-build

# 板上已是目標韌體：只跑序列注入判讀
/path/to/muse-gadget-ai-passport/scripts/debug-drive.py --only-inject

# log 放指定位置（例：跟其他輪次證據放一起）
.../debug-drive.py --skip-build --log-dir <dir> --log-name serial-fix10-drive.log
```

python 選擇：用 IDF python env（含 pyserial）：

```bash
<proj>/.tools/.espressif/python_env/*/bin/python scripts/debug-drive.py --skip-build
```

`debug-drive.py` 的 preflight 會先檢查並明示補法：序列埠不存在、缺 pyserial、SDK clone 不存在、token 檔缺失。`build.sh`/`flash.sh` 的同類檢查訊息也都附補法，不要繞過它們硬跑。

## 每步輸入／輸出／失敗判讀

| 步 | 輸入 | 輸出（log 關鍵字） | FAIL 判讀 |
|---|---|---|---|
| 建置 `build.sh` | patches 已 apply 的 SDK clone、token 檔 | `built: …/muse-gadget.bin`＋SHA-256 | 看腳本錯誤訊息補路徑/token；注意「路徑不一致」是 symlink canonicalize 問題，腳本已處理 |
| 刷機 `flash.sh` | `/dev/ttyACM0`、EdgeWeave 備份檔 | `backup verified: …`、`Hash of data verified` | 備份 SHA 不符＝中止（檔案損壞或指錯），不要刪腳本檢查硬刷 |
| 開機註冊 | 板子已配對的家用 Wi-Fi | `sent link.register (3212 bytes)`、`link.register acked` | 90s 無 acked：查 Wi-Fi（heartbeat `wifi=up`？）、配對、token 是否被建置注入 |
| `passport.card` | 短 JSON | `cmd passport.card -> ok: card shown big=… rows=… dur=…` | `error: invalid_params…` 看訊息欄位；`unavailable`＝UI 未就緒（開機太早） |
| `passport.hist` | 一行文字 | `cmd passport.hist -> ok: hist stored`＋`reply stored dup=… count=…` | 空字串才會錯；此步也驗證歷史 store 函式 |
| `passport.ask` | 一句話（要求模型呼叫 `passport.show_card`） | 依序：`cmd passport.ask -> ok: text turn started` → `text turn holes: int8 largest …` → `turn heap text-upload-done` → `invoke request: command=passport.show_card` → `passport hook: show_card shown` → `reply after …` → `passport hist: reply stored` | 見下方斷點分類表；總時限 240s（`--ask-timeout` 可調） |
| `passport.up` ×3 | 無 | `passport hist: show n/N card=0/1`（card=1 為資訊卡） | `browse declined`＝沒有歷史或正在回合/選單中；連發間隔要 ≥1s（pending step 單槽） |
| `passport.down` | 無 | `cmd passport.down= -> ok: browse newer queued` | 不在瀏覽中按 down 是開選單（原語意），此步須在 up 之後連續做 |

## 斷點分類表（ask 段 FAIL 時看 log 哪一行）

| log 現象 | 歸類 | 下一步 |
|---|---|---|
| `text turn refused` | 環境/忙碌 | 語音回合進行中或未配對；等閒置再跑 |
| `request TX held` 連續出現後 `CAN'T REACH MUSE` | 韌體路徑（TX 閘） | DMA free 被壓破（大 stack/副本）；查 `turn heap` 探針與當時是否有卡片在屏 |
| `alloc(8365) failed`＋`rx error`/`session ending` | 韌體路徑（洞競爭） | session 會自動重連，invoke 可能還會從新 session 到、但回覆遺失。看發生時機（上傳中/ACK 後/回覆中）與當時洞大小（`text turn holes` 行）；對照 FIX10 §1 的修法演進，不要只加 settle 硬湊 |
| `turn failed: LOST CONNECTION TO MUSE` | 同上（session 斷線） | 同上 |
| invoke/shown 有、reply stored 無 | 回合後段 | subscribe 已斷或回覆逾時；看 `reply after` 有沒有、session 是否中途重連 |
| started 有、invoke 無、但 `reply after` 有文字 | **模型行為** | 韌體路徑已通（文字往返成功），模型選擇用文字回答沒呼叫工具；改 ask 句子讓意圖更明確，不改韌體 |
| invoke 有、shown 無 | 模型 payload 被拒待自修 | 看回覆文字是否提到錯誤；handler 的錯誤碼回給模型，模型可能自修再呼（log 會再出現一筆 invoke） |
| 全 PASS 但卡片內容截斷 | 預期行為 | FIX10 後欄位上限變小（title 48 / body 192 等），長文字截斷屬設計；要更長需先還洞給 arena |

## 常見卡點

- **序列埠被佔用**：drive 會印 `serial error …`。先確認是哪個自己開的程序（`fuser -v /dev/ttyACM0` 或 `lsof /dev/ttyACM0`）再關，不要 kill 不明程序；或換 `--port`。重複開 capture、舊的 `capture.py` 沒關最常見。
- **裝置不在**：`ls /dev/ttyACM*` 為空＝USB 沒插好或線材問題；`/dev/ttyACM0` 存在但開板無 log＝可能是別的 USB 序列裝置（`lsusb` 看 303a:1001 是 ESP USB-JTAG）。
- **SAFE 模式**：開機 log 出現 bootguard/SAFE 時，正常 console 不可用。序列送 `>safe=0` 離開 SAFE（會重啟進正常模式）；配對/NVS 都保留。懷疑韌體掛在 SAFE 時先看前 80 行 log 有無 `SAFE` 字樣再送。
- **Wi-Fi 未連上**：heartbeat `wifi=down`、`link.register held`。用 `>wifi.ssid=`/`>wifi.pass=`/`>wifi.connect` 三行補（`wifi.pass` 遮蔽 log）；或查路由器。注意 `wifi.connect` 會 busy 等待段。
- **ask 期間按 talk**：語音端會被拒（`turn begin refused`），ask 不受影響地跑完；反之語音回合中送 ask 會被拒（`text turn refused`）。判讀時先看 log 有無這兩行，不要誤判成路徑壞掉。
- **bench talk 注入無效**：`key=talk,MS`、`d`/`u` 走按鍵＋語音管線，USB CDC 路徑三試未達 parser（FIX8 已知）。要觸發回合用 `passport.ask`，不要再用 bench talk 驗證文字路。
- **model 回覆很慢**：invoke 慢不必然是韌體問題；`--ask-timeout` 預設 240s 已涵蓋 scroll 等待（回覆越長、DONE 前要走完 reading pace）。先看 `reply after` 時間戳再歸因。

## log 位置與遮蔽

- 預設 `<proj>/logs/debug-<YYYYMMDD>/serial-debug-drive.log`（`logs/` 已 gitignore）。
- 主 session 收尾時可 `--log-dir` 指到 boss-desk 證據目錄與同輪其他 log 放一起。
- 遮蔽：mgst_ token 與 card/hist/ask 三段注入文字不入 log（harness 行只記字元數；板子端 `report()` 同樣遮蔽）；Muse 回覆文字（`reply after` 行）保留，那是斷點分類的證據。
