# muse-gadget-ai-passport

Boss 的 AI Passport（ESP32-C3，FoloToy 玩具板，repo 外的 EdgeWeave 專案在用）刷 Muse Gadget SDK 韌體的維護專案。

上游：https://github.com/facebookincubator/muse-gadget-sdk（Apache 2.0），鎖定 commit `799c86f2ef4785d2f6da577400b65825ae059af3`。官方對 AI Passport 的支援標示 experimental，實測有兩個韌體 bug 在本專案修：

- `patches/0001-inbound-in-place-ai-passport.patch`：control session 少了 inbound in-place 解密，多佔 12 KB，DMA 空餘低於保留門檻，`link.register` 永遠送不出去（畫面 CAN'T REACH MUSE、裝置列表不出現）。已於 2026-12-11 在實機驗證：register acked、斷線重連再註冊成功。
- `patches/0002-request-tx-pump-ai-passport.patch`：request TX pump 的門檻與佇列順序問題，語音回合送音訊分段時失敗（畫面 CAN'T KEEP UP）。修復中，匯出後以 patch 檔內的說明為準。

硬體事實：ESP32-C3 無 PSRAM，開機 heap最大的連續塊僅約 40 KB，閒置 largest-fb 約 10–12 KB。所有修正都圍繞「無 PSRAM 板的記憶體預算」。

## 目錄慣例

- `upstream/muse-gadget-sdk/`：官方 SDK 的 clone（gitignored，不進本專案版控）。建置前先在該目錄 apply `patches/` 全部 patch。
- `patches/`：依序可 apply 的修正檔，檔名帶序號。種子基準 commit 見上。
- `scripts/`：build / flash / capture 操作腳本。
- 韌體產出放 `upstream/muse-gadget-sdk/esp32/build-muse-ai-passport/`（gitignored）。

## 工具鏈

- ESP-IDF 必須 v6.0.3（官方鎖版，其他版本不支援）。路徑慣例（`scripts/build.sh`/`flash.sh`/`debug-drive.py` 共用，環境變數優先）：`IDF_PATH` → 本專案 `.tools/esp-idf-v6.0.3`；`IDF_TOOLS_PATH` → `.tools/.espressif` → `~/.espressif`；`SDK_DIR` → `upstream/muse-gadget-sdk`。慣例位置可以是 symlink——本機 `.tools/` 與 `upstream/muse-gadget-sdk` 都 symlink 指向 boss-desk 調查目錄（`out/muse-recon-2026-12-10/gadget-check/`）既有的 clone 與工具鏈，腳本一律 canonicalize 後使用（建置快取以絕對路徑為鍵）。缺任何一項時腳本錯誤訊息會指明補法。實體機 debug 一條龍（建置→刷機→注入→判讀）見 `docs/debug-workflow.md`。
- 既有 ESP-IDF v5.5.2 在 `~/Projects/.tools/esp-idf-v5.5.2`，與本專案無關，不要混用。

## 安全與備份（動任何刷機前先讀）

- EdgeWeave 原韌體完整備份在 `~/Projects/ai-passport-web/backups/`（整片 8 MB 讀回兩遍一致的檔案，SHA-256 見 boss-desk 的 `out/muse-recon-2026-12-10/aipassport-backup/BACKUP.md`）。該目錄被 gitignore，備份含金鑰可能性，一律當敏感檔。
- SDK token 只存 `~/.config/muse-gadget/sdk_token`（600），建置時注入建置目錄的 sdkconfig（該檔 gitignored）。token 值不得入本 repo、log 或報告。
- 刷機不 erase 即可保留配對（NVS）。只有官方 AI Passport 文件明示的流程才需要 erase，且必須先複驗備份雜湊。

## 狀態

2026-12-11：patch 0001 已實機驗證；patch 0002 修復與回合驗收進行中（證據與時間線在 boss-desk 的 `out/muse-recon-2026-12-10/gadget-flash/`）。
