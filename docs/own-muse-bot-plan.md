# 自有 Muse Bot 架構與階段規劃（粗規劃，只規劃不實作）

日期：2026-12-11。範圍：Boss 考慮的「我們自有版本的 Muse Bot」——用自己養的裝置與主機接 Muse，而不是裝官方 App。

家底前提（已抽查，非照抄）：AI Passport（ESP32-C3，無 PSRAM）已刷自有 patch 韌體上線，經五輪修復後多回合壓測穩定改善中（`README.md:5-10`、`patches/0001–0007`、boss-desk `gadget-flash/debug-20261211/FIX2.md–FIX5.md`）；aipc 是 Bazzite 常開主機（區網 192.168.3.249，另有 Tailscale），systemd user 服務慣例沿用 aipc-flow 模式（`REPORT-linux-aipc.md:110`）。

證據標記：【實測】實際觀察；【官方宣稱】官方頁面文字；【推論】由證據推得；【未取得】查不到或需登入／實機，下文不補猜。

## 0. 一句話結論

推薦主線是 **B（aipc 中樞型）為骨架、A（Gadget 直連）為板子路徑、C（自有 CLI）凍結為後備**：板子繼續用官方 Gadget 協定直連 Muse，不經中繼；aipc 只新增兩個角色——Linux gadget 試點與佈建／維運中心；cookies 路線不啟動實作，只保留既有設計，等 Phase 3 決策點與 E1002 二選一。

理由一句話：A 已在實機跑通且身分模型最乾淨，但單靠 A 沒有佈建與維運中心，多板艦隊會失控；C 的條款灰區與協定漂移不適合單人長期養，現在啟動等於多養一條上游。

## 1. 三個候選產品形態

### 1.1 A 家：Gadget 艦隊型（官方直連，多板各自上 Muse）

每張 ESP32 板刷官方 Gadget SDK 韌體（加本專案 patch），各自以 SDK token 注入建置、手機 BLE 配對取得 device token，直連 `wss://hatch.metaaivm.com/v1/noise`，以 `link.register` 宣告能力、接受 VM 的 `link.invoke`（`REPORT-gadgets.md:20,44-48,54-57`）【實測讀碼】。AI Passport 是第一張艦隊成員；其次是有 PSRAM 的板（如 reTerminal E1002，SDK 已支援且在 web-flasher 25 板內，`REPORT-gadgets.md:183,191`）【實測】。BLE-only 板改由手機 App 中繼同一條 device session（`REPORT-gadgets.md:35`）。

### 1.2 B 家：aipc 中樞型（aipc 同時三角色）

aipc 同時是：(i) Linux gadget——裝官方 Linux SDK，被 Muse 以 `system.run`／檔案指令遙控（系統管理、Home Assistant 等，`REPORT-gadgets.md:118-142,160`）；(ii) 橋接——非 gadget 板（如既有 EdgeWeave 板）走區網 WebSocket 經 aipc 轉發（`REPORT-linux-aipc.md:146-152` 的 JSON 介面設計）；(iii) 配對／維運中心——多 Wi-Fi 佈建流程、韌體建置與分發（OTA 構想一節見 §2.3）。三角色共用同一台常開主機，但憑證彼此獨立（見 §2.2）。

### 1.3 C 家：自有 CLI／用戶端型（cookies 換 token 路線）

照 muse-cli 的路子自寫協定用戶端：借用瀏覽器已登入的 `hatch_sess` cookie → `POST /api/auth/check`、`POST /api/hatch/token` 換 token → Noise XX → protobuf 信封包 HTTP 形狀請求到個人 VM（知識庫 `kb/研究/muse-bot-API與ESP32串接-2026-12-10.md` L27–40 切片；`REPORT-linux-aipc.md:75-77`）【實測讀碼】。供 agent／cron／腳本驅動，也可作 aipc 橋接的上游實作，替代依賴第三方 repo（`nikships/muse-cli` Python 上游、`OpenSWE/muse-bot` TS 移植，`REPORT-linux-aipc.md:71-77`）。

### 1.4 比較表

| 面向 | A Gadget 艦隊 | B aipc 中樞 | C 自有 CLI |
|---|---|---|---|
| 上游身分 | 裝置 device token，gadget node（`gadget-<id>`，`REPORT-gadgets.md:38`） | Linux gadget 同左；橋接子角色為 owner cookies | Boss 主帳號 cookies，owner 身分 |
| 認證門檻 | SDK token 人工領取＋手機配對一次（`REPORT-gadgets.md:74-77`） | 同左；橋接子角色另需登入匯入 cookies 一次 | Boss 登入一次匯入 cookies，之後顧過期輪換（頻率【未取得】，`REPORT-linux-aipc.md:225`） |
| 條款風險 | SDK Terms：個人非商業、一 token 至多 50 台、可隨時撤銷（`REPORT-gadgets.md:204-210`）【官方宣稱】 | 同 A；Linux gadget 另有 `system.run` 權限面風險（§3 Phase 2） | 明文禁反向工程／規避存取控制（附加條款 4.20／4.6 等），灰區偏違規（知識庫頁 L45–50 切片）【官方宣稱】 |
| 協定漂移 | 官方韌體跟版；伺服器端變更無 SLA（SDK Terms 第 5 條 as-is） | 同 A，另加 Bazzite 系統層存續風險（【未取得】，`REPORT-gadgets.md:169-170`） | unversioned internal API，漂移即整群失敗，需重萃取（`REPORT-linux-aipc.md:77,120`） |
| 維護成本 | 每板 patch 重整；板越多越線性增加 | A 的成本＋一台 Linux gadget＋佈建中心 | 路由表 258–457 條跟版＋Noise／分幀坑，最重 |
| 單人可否長期養 | 可（板數少時）；艦隊化後需 OTA／批次佈建才可持續 | 可，但三角色勿同時啟動（見 §2.1） | 不建議長期養；上游單一作者節奏自保即可 |

補充判讀：REPORT-gadgets §7.2 已定調「官方路先行、aipc Linux gadget 另外評估、muse-cli 橋接保留設計不刪」（`REPORT-gadgets.md:249-253`），本規劃與該順序一致，差別只在把「另外評估」具體化為 B 的三角色分階段啟動。

## 2. 推薦主線架構（B 骨架＋A 路徑，C 凍結）

### 2.1 架構圖（文字版）

```text
[AI Passport (C3, Muse Gadget 韌體)] --Wi-Fi 直連-->+
[E1002 等 PSRAM 板 (Muse Gadget 韌體)] --Wi-Fi 直連-->+--> [Muse 個人 VM
[新板 (web-flasher)] --------------------直連-------->+]      hatch.metaaivm.com
                                                              ^ Noise XX
[手機 App] --BLE 配對(provision_v2)--> 上述各板              | link.register /
                                                              | link.invoke
[aipc (Bazzite 常開主機)]                                     |
  |- Linux gadget (Phase 2 試點後) --直連---------------------+
  |- 佈建/維運中心: SDK token 注入建置、patch 同步、刷機腳本
  |- 橋接轉發 (預設關閉): 非 gadget 板 --區網 WS--> aipc --(C 路線)--> VM
  `- EdgeWeave Hub 介面 (可選單向, 見 2.4)
```

關鍵決策：**三角色不同時全開**。Phase 2 只開 Linux gadget 試點驗 `system.run` 權限模型；橋接轉發預設關閉，只有出現「無 PSRAM 板開不了 tunnel 又想用」或「需以 owner 身分在主聊天發訊」的具體需求才啟動，且啟動即代表 C 路線解凍，須經 Phase 3 決策（見 §3）。這條沿用 REPORT-gadgets 的判讀：gadget 版 aipc 是「被遙控的主機」、橋接版是「替板子轉發的翻譯機」，同裝只會權限面重疊、維護加倍（`REPORT-gadgets.md:93`）【推論】。

### 2.2 每條鏈的認證持有者

| 鏈 | 認證放哪 | 持有者 | 失效時 |
|---|---|---|---|
| 板子直連 VM | SDK token（建置注入 sdkconfig／NVS＋手機配對帶給 App，`REPORT-gadgets.md:108-114`）；device token pair 存板 NVS（`firmware-extensibility.md` §3.5 的 `homehub` namespace） | 板 | `device_token/refresh` 輪換；401 須重配（`REPORT-gadgets.md:79`） |
| Linux gadget 直連 VM | SDK token 存 `/var/lib/musegadget/sdk_token`（0600 root-only，`REPORT-gadgets.md:149`）；service 以 root 跑、指令降權到 `--run-as` 帳號（`REPORT-gadgets.md:160`） | aipc（系統層） | 同上輪換；401 重配 |
| 橋接轉發（凍結中） | `hatch_sess` jar `~/.config/muse-bridge/`（0700／0600，`REPORT-linux-aipc.md:140,156`） | aipc（使用者層） | 停送、板端顯示需重新登入（`REPORT-linux-aipc.md:142,151`） |
| 佈建中心 | SDK token 原文只存 `~/.config/muse-gadget/sdk_token`（0600，`scripts/build.sh` 讀取注入建置目錄才用） | aipc（Boss 本機帳號） | 換 token 須重刷／重配（`REPORT-gadgets.md:114`） |

原則：三種憑證互不共用、互不備份到對方目錄；任何憑證值不入 repo、不入 log、不入報告（`REPORT-linux-aipc.md:156,180`；`scripts/build.sh`、`scripts/flash.sh` 已如此實作）。

### 2.3 訊號流與離線行為

- **板子→VM（直連，現行）**：語音回合走 Noise 內 `/chat/stream`，控制走 `/api/gadget/control` 的 `link.register`／`link.invoke`（`REPORT-gadgets.md:48,54-57`）。板端 Wi-Fi keeper 負責換網路（見 Phase 1）；VM session 斷線時板端自重連（tunnel ping 約 65 秒／150 秒無聲後重連，`REPORT-gadgets.md:79`）。
- **aipc 離線時**：直連板不受影響（這是 A 路徑相對橋接的優勢，`REPORT-gadgets.md:246`）。只有佈建／維運與 Linux gadget 受影響。
- **VM 睡著時**：閘道回 502／503，喚醒走 `POST /api/hatch/vm/wake`（知識庫頁 L27–40 切片）。橋接凍結中，此行為只影響板端重連退避，不需另寫喚醒邏輯。
- **OTA 構想（Phase 4）**：AI Passport partition 已是雙槽 OTA 配置（各約 3.97 MB，本體 3,674,112 bytes 剩約 380 KB），但 overlay 明寫關閉原因是下載需要的 RAM 與 session 衝突、未驗證（`firmware-extensibility.md` §3.4，`devices/sdkconfig.muse-ai-passport:35-36`）。故 OTA 只列構想：先實測「停 session 後下載」的工作集，再談分發；在此之前一律 USB 刷機。

### 2.4 與 EdgeWeave 既有系統的接點

事實：EdgeWeave 是另一套板端平台——各板把能力註冊成 capability 進 Hub 的能力池，裝置經 BorrowLink 與 Hub 通訊，app 安裝不動韌體、韌體更新走 Molt（`~/Projects/edgeweave/README.md:3-10`）【實測讀檔】。AI Passport 在 EdgeWeave 專案的原韌體已整片備份（`README.md:26`），目前這張板刷的是 Muse Gadget 韌體，物理上**同一張板同一時間只能跑一套韌體**【推論】。

結論：**韌體層不打通，服務層可選單向打通**。

- 不打通韌體：不嘗試在一張板上同時跑 EdgeWeave app 與 Muse Gadget 韌體；Muse 的 `display.*`／語音面由 VM 經 `link.invoke` 控制（AI Passport PSRAM 依賴的 `display.*` 未宣告，`firmware-extensibility.md` §3.2），EdgeWeave app 無法共存於同一螢幕。
- 可選單向接點（Phase 3 之後才評估）：aipc 上若啟動橋接（C 路線解凍時），可把「對 Muse 發訊／讀回覆」包成一個 EdgeWeave Hub 的 host service capability，供 EdgeWeave app 呼叫；方向只許 EdgeWeave → Muse，不許 Muse 的 `system.run` 反向伸進 EdgeWeave Hub（權限邊界見 Phase 2）。
- 備份還原路徑保持不變：EdgeWeave 原韌體備份 SHA-256 複驗（`scripts/flash.sh` 內建）是回滾唯一正式路徑，不因 Muse 計畫而放寬。

## 3. 分階段路線

工作量皆為【推論】粗估（單人、含實機驗證的等待時間不計），標明以便日後校正。

### Phase 0：已完成——AI Passport patch 與多回合壓測

- 目標：無 PSRAM 板在官方韌體上跑通語音回合。
- 交付物：`patches/0001–0007`（0001 inbound in-place 解密省 12 KB、0002 request TX pump 門檻、0003 16 KB 回覆幀接收、0004 cancel purge＋heap 探針、0005 codec 爆音靜音序列、0006 回覆等待前釋放 turn 緩衝、0007 chirp 攻擊漸升）、`scripts/build.sh`／`flash.sh`／`capture.py`、`docs/firmware-extensibility.md` 審計（`README.md:7-8`、FIX2–FIX5）。
- 主要風險：已由五輪修復帳面覆蓋；剩餘未歸因暫態（FIX5 誠實缺口：600 ms 窗口內 ≥1863 bytes 被切走的配置來源無 alloc tracer）留待壓測判讀。
- Boss 本人事項：按鍵壓測與聽爆音有無（只有耳朵與按鍵能驗的，歸 Boss）。
- 工作量：已完成，不估。

### Phase 1：多 Wi-Fi 佈建流程落地

- 目標：Boss 帶板子在家／辦公室雙場域切換可用，不靠重刷。
- 現況判讀：韌體本體已支援存 8 組、訊號挑選、舊網消失自動換組、配對新增自動附帶舊組（`firmware-extensibility.md` §1.8 對照表）；缺口只有兩個——「連得上但不能用」（captive portal／ISP 斷線）不換組、連線中不主動漫遊（同 §1.8）。
- 交付物（依序）：(1) 佈建流程文件——手機 App 完整重配加第二組的步驟＋裝置設定頁手動路徑的實機驗證結果（手機原生入口存在與否【未取得】，`firmware-extensibility.md` 不確定點 3）；(2) L3 fallback 小 patch（§2.1 第一階段：`wifi_health_tick`＋`join_saved_networks` 加 `exclude_ssid` 參數，常駐約 100–200 B，`firmware-extensibility.md` §2.1、§2.4）；(3) 雙網路實機驗收（正常組＋只給 DHCP 不通外網組，驗 SUSPECT→PROBE_NEXT→RESTORE）。漫遊（第二階段）列選做，不排期。
- 主要風險：現行多網路路徑從未在實機跑過雙組（`firmware-extensibility.md` 不確定點 1）；L3 門檻誤判 VM 剛喚醒的慢應答（同 §2.1 防誤傷條）。
- Boss 本人事項：提供第二個場域的 Wi-Fi 密碼（只在手機／裝置輸入，不入 repo）；帶板子到第二場域按一次 talk 鍵配合驗收。
- 工作量【推論】：流程文件＋實機驗證 0.5–1 天；L3 patch＋雙網驗收另計 1–2 天。

### Phase 2：aipc Linux gadget 試點（含 --run-as 專用帳號）

- 目標：驗證「Muse 直接對 aipc 下指令」在 Bazzite 上可行且權限可控，再決定是否常駐。
- 權限設計（照 `REPORT-gadgets.md` §4，不自創）：service 本體 root 跑（管 BLE 與憑證），所有 Muse 觸發指令降權到 `--run-as` 帳號執行、絕不以 root 跑（`linux/src/musegadget/executor.py:14-18,193-218`）；預設 `system.run` 無指令白名單，`--run-as` 有多大權限 Muse 就有多大（`REPORT-gadgets.md:160`）。據此設計專用帳號：`musegadget` 專用非 sudo 帳號、家目錄權限收緊、不加入任何 sudo 群組、state 目錄 0700；安裝器本身查到帳號有 sudo 會拒絕並警告（`linux/install.sh:430-457`，`REPORT-gadgets.md:140`）。
- 交付物：(1) 試裝紀錄——依賴套件本機已全裝（`REPORT-gadgets.md:168`）、要寫的系統路徑清單（`/opt/musegadget`、unit、BlueZ MTU 設定，存續性【未取得】，同 §169-170）；(2) 一個低風險試點指令（如 `device.health` 讀數或滴答 `system.run` 驗證降權身分）；(3) 守衛範例評估——repo 附 `command_guard` 政策守衛，但注意上游 2026-12-11 已修「只允許字面指令行」一類問題（見 §5 查核），採用前核對版本。
- 主要風險：Bazzite／rpm-ostree 升級後系統層變更存續性未驗證、SELinux 在 Bazzite 的行為未取得（`REPORT-gadgets.md:169-170`）；root service＋遠端 bash 的權限面在常開主機上必須先想清楚（`REPORT-gadgets.md:171`）。
- Boss 本人事項：授權建立專用帳號這類系統變更前確認一次；手機配對時按確認（`confirm_app`，`REPORT-gadgets.md:76`）。
- 工作量【推論】：試裝＋權限驗證 0.5–1 天；若 Bazzite 存續性出問題，備援是在 Pi／Fedora VM 先驗（另計）。

### Phase 3：決策點——第二張板 E1002 完整體驗 或 自有 CLI，二選一

這是全計畫唯一需要 Boss 選邊的點，兩案不可同時啟動（同時養兩條上游是 §4 明禁）：

| 選項 | 做什麼 | 得到什麼 | 代價【推論】 |
|---|---|---|---|
| 3A E1002 完整體驗（推薦先行） | reTerminal E1002（S3＋8 MB PSRAM）走 web-flasher 免工具鏈或官方 sdkconfig（`REPORT-gadgets.md:183,191`），驗完整 Bot 體驗（大螢幕電子紙、推送顯示） | 第二張艦隊成員；驗證「PSRAM 板是否零 patch 或少 patch」這個關鍵假設 | 0.5–1 天刷機配對驗證；板子若無實體【未取得】需 Boss 確認 |
| 3B 自有 CLI 啟動 | 照 `REPORT-linux-aipc.md` §5.3 接法 A（包 CLI 子程序）先驗證協定通不通，再決定 import 或自寫薄封裝；解凍橋接轉發子角色 | agent／cron 可程式化驅動 Muse；非 gadget 板可經 aipc 轉發 | 驗證 0.5–1 天起，正式養護無上限（協定漂移跟版） |

判準（給 Boss 一句話）：若需求是「多一張好用的板子」選 3A；若需求是「程式要自動跟 Muse 說話」才選 3B。3B 選定即代表接受 §1.4 C 欄的條款灰區與長期跟版成本，須另立正式單，不在本規劃內自動生效。

- Boss 本人事項：3A 只需配對按鍵與確認實體；3B 需本人登入 muse.ai 並匯入 cookies 一次（值只進本機 600 檔案，`REPORT-linux-aipc.md:213-216`）。
- 主要風險：3A 的風險低（官方已支援板）；3B 的風險是標準 Noise 是否適用 Boss 帳號未驗、TLS 指紋是否被拒，皆【未取得】（`REPORT-linux-aipc.md:126,224`），唯有登入實跑可判。

### Phase 4：艦隊化維運——patch 同步上游與一鍵分發

- 目標：板子從 1 張長到多張後，新人（或半年後的 Boss 自己）仍能可重現地建置、刷機、回滾。
- 交付物：(1) patch 同步流程——鎖定上游 commit（現鎖 `799c86f`，見 §5）＋定期 rebase 檢查清單＋乾淨 tree 重建驗證（FIX2 §4 的做法：單獨 apply 檢查＋整份 diff 一致）；(2) 一鍵刷機流程固化——`scripts/build.sh`／`flash.sh` 已有 token 注入與備份 SHA-256 複驗，補「多板批次」包裝（板型參數、批次建置、刷後閒置驗證 log 自動判讀，如 `link.register acked` 出現與否）；(3) OTA 評估門檻——先實測 AI Passport 停 session 下載的 heap 工作集（`firmware-extensibility.md` §3.4），過不了就維持 USB，不硬開。
- 主要風險：上游 `04b5030` 已把 portable 函式庫搬到 `xplat/`（168 檔變更，§5 查核），後續 rebase 需逐 patch 核對路徑與行號；艦隊越大、patch 重整成本越高，此風險與板數正相關。
- Boss 本人事項：只有領／換 SDK token 與配對按鍵；刷機本身不需在場（腳本備份複驗會擋下壞備份）。
- 工作量【推論】：流程固化 1–2 天；OTA 若要做另計 2–5 天（含 RAM 實測與失敗回滾設計），不做不扣分。

## 4. 明確不要做的事（反範圍）

1. **不用 SDK token 做商業散佈或公開上架**——SDK Terms 明定個人非商業、至多嵌入 50 台，違者可撤 token 且須從已分享裝置移除（`REPORT-gadgets.md:205-206,209`）。
2. **不把任何 token／cookies 寫進 repo、log、報告或知識庫**——憑證外洩即等同帳號外洩（`REPORT-linux-aipc.md:156`；本專案 `scripts/` 已落實，維持不破）。
3. **不同時養兩條上游**——A 直連已跑通時不同批啟動 C；C 一旦啟動即凍結新板直連擴張，二者擇一為當期主線（§3 Phase 3）。
4. **不在 aipc 上以有 sudo 的帳號當 `--run-as`**——等於把主機管理權整台交給 VM（`REPORT-gadgets.md:140,160`）。
5. **不硬控網頁 DOM 當橋接**——脆弱且需登入後量測，成本高於協定路線（`REPORT-linux-aipc.md:124`）；DOM 只配當登入成功的探針。
6. **不為顯示／漫遊等次要功能硬開 PSRAM 依賴**——AI Passport 的 `display.*`、即時語音、OTA 皆卡 RAM（`firmware-extensibility.md` §3.2、§3.4），先量 heap 再談，不預設可開。
7. **不混用 ESP-IDF 版本**——Gadget SDK 鎖 v6.0.3，既有 v5.5.2 與本專案無關（`README.md:21-22`、`REPORT-gadgets.md:101`）。

## 5. 與上游的關係

### 5.1 上游當下狀態（2026-12-11 查核，非假設）

`facebookincubator/muse-gadget-sdk` 的 main 已推進到 `83e5d8850`（2026-12-11），`pushed_at=2026-12-11T03:13:48Z`，授權 Apache-2.0（GitHub API 實測）。自本專案鎖定點 `799c86f` 到 main 共 5 個 commit，含 `04b5030`「Move the portable libraries to xplat/ (#691)」（168 檔變更）與 `a4ddaac`「command_guard allows only literal command lines」等。

### 5.2 0001／0002／0003 是否已在上游修掉：沒有

查核方法：淺 clone main 後對本專案三個 patch 的目標檔 `esp32/main/noise_control.cpp` 做 `git diff 799c86f origin/main`，結果**空 diff**（該檔在兩點間零變更）【實測】。逐點核對 main 現行碼仍為未修狀態：

- 0001：`INBOUND_IN_PLACE` 條件仍只有 `CONFIG_MUSE_BOARD_M5STACK_CARDPUTER_ADV`（main `noise_control.cpp:231-243` 一帶，AI Passport 未入列）。
- 0002：`REQ_TLS_BLOCK` 仍為 `(CONFIG_MBEDTLS_SSL_OUT_CONTENT_LEN + 512)`（main `:1460`），無 `REQ_TLS_RECORD_MAX`。
- 0003：`WS_RX_BUF_SIZE` 對 AI Passport 仍走 `SVC_FRAME_SCRATCH + 1024`（main `:226-230`），無 `SR_FRAME_SCRATCH` 拆分。

結論：三個 bug 在上游 main **均未修**，本專案 patch 目前是唯一修法；「等上游修好就不用養 patch」在查核當下不成立。

### 5.3 何時提 PR、提哪些

- **0001 可提（品質最高）**：改動單一條件、省 12 KB 的理由有實機證據（`README.md:7` register acked）、不影響其他板。提 PR 前補一頁說明：DMA 空餘低於 16 KB reserve 導致 `link.register` 永遠送不出的因果鏈（patch 註解已寫）。
- **0002 可提但須拆**：本體修法（`REQ_TLS_RECORD_MAX` 取實際 record 上限＋等空間先於配置）可提；其中閘門 WIN log 類調試輔助應拆成獨立 commit 或留在本地版，避免上游審查負擔。
- **0003 可提但須附量化**：零總量增減的緩衝互換（rx 17 KB／sr 8 KB）需附 FIX3 的數字（16424 幀、reserve 門檻否決表）才站得住；否則上游很難判斷 sr 縮小的安全依據（單 frame 直解路徑）。
- **0004–0007 先不提**：皆含 AI Passport 板級假設（amp 恆開、turn 緩衝生命週期、chirp 波形），通用化程度低；待 Phase 4 rebase 時再逐一評估能否抽象為板級旗標。
- 時機：建議在 Phase 4 patch 同步時一次提三個（同屬 `noise_control.cpp`、同一根因層——無 PSRAM 板記憶體預算），附壓測 log 證據（遮蔽版）；`xplat/` 搬移後需先 rebase 驗證三 patch 仍乾淨 apply 再提。

### 5.4 License 相容位置

- 上游 SDK 為 Apache-2.0（`LICENSE` 檔首【實測】），允許修改與散佈；本專案 patches 是對上游的衍生修改，散佈時須保留上游著作權與授權聲明（Apache-2.0 第 4 條的一般要求，本節為規劃判讀，非法律意見）。
- **關鍵分界**：Apache 授權管「程式碼」，SDK Terms 管「接 Muse 的權利」，兩者獨立——Terms 第 7 條明寫 Apache 不限制，但 Apache 亦不包含 token 權利（`REPORT-gadgets.md:210,227`）【官方宣稱】。故提 PR 或分享 patch 都不觸碰 Terms；把 patch 宣稱成「官方支援」或用 token 散佈裝置才觸線（§4 第 1 條）。
- 本專案自身授權：`muse-gadget-ai-passport` 目前無獨立 `LICENSE` 檔【未取得】，`README.md` 只註明上游 Apache 2.0（`README.md:5`）。規劃建議：要嘛明示「沿用上游 Apache-2.0（含 patches）」、要嘛加上自有聲明；在定案前不對外散佈本專案內容（個人自用不受影響）。

## 6. 未取得項目總表

| 項目 | 原因 | 補齊方式 |
|---|---|---|
| `hatch_sess` 壽命、標準 Noise 是否適用 Boss 帳號、TLS 指紋是否被拒 | 需真實登入實跑（`REPORT-linux-aipc.md:224-225`） | Phase 3 選 3B 時由 Boss 本人登入驗證 |
| Linux SDK 在 Bazzite 升級後存續性、SELinux 行為 | 未實裝（`REPORT-gadgets.md:169-170`） | Phase 2 試裝後經歷一次升級觀察 |
| 手機 App 是否露出「加一組網路」入口 | 原生 App 不在審計範圍（`firmware-extensibility.md` 不確定點 3） | Phase 1 由 Boss 手機實走一次 |
| E1002 等實體是否在手 | 只對照目錄名（`REPORT-gadgets.md:191-193`） | Boss 確認實體清單後定 Phase 3 選項 |
| `settings/sdk-tokens` 是否另有訂閱／地區閘門 | 需登入該頁（`REPORT-gadgets.md:222-223`） | Boss 領 token 時順手回報畫面文字（不貼值） |
| OTA 在 AI Passport 的 RAM 行不行 | 只有 overlay 一句「未驗證」（`firmware-extensibility.md` §3.4） | Phase 4 實測 heap 後再判 |

## 7. 一句話總結

板子直連已是現成主線、aipc 中樞是骨架、C 路線凍結待選；最小下一步是 Phase 1 的雙場域驗收（不需寫新碼也能先驗流程），最大決策點是 Phase 3 的 E1002 或自有 CLI 二選一，最大風險是把 `system.run` 權限與 cookies 灰區同時引入一台常開主機——故權限與上游都採「一次只開一個」的節奏。



