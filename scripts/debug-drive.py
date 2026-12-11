#!/usr/bin/env python3
"""AI Passport 實體機 debug 一條龍：建置（可跳）→ 刷機 → 序列擷取 → 注入序列 → 判讀。

用法（從任意工作目錄執行，路徑以腳本位置為錨）：
  scripts/debug-drive.py                      完整跑（建置＋刷機＋注入判讀）
  scripts/debug-drive.py --skip-build         韌體未變時跳過建置（仍刷機）
  scripts/debug-drive.py --only-inject        只跑序列注入判讀（不建置不刷機）
  scripts/debug-drive.py --port /dev/ttyACM1  指定序列埠（預設 /dev/ttyACM0）
  --log-dir DIR --log-name NAME.log           log 落點（預設 <proj>/logs/debug-<日期>/serial-debug-drive.log）

注入序列（依序，都走既有 wired console `>` 行）：
  passport.card=<json>   本機卡片注入（patch 0012，與 link.invoke 同一 parse/render）
  passport.hist=<text>   歷史寫入（與真實回覆同一 store）
  passport.ask=<text>    板子自發文字回合（patch 0013），模型應回呼 passport.show_card
  passport.up ×3         上鍵回顧步進（log 讀 card=0/1 判種類）
  passport.down          下鍵往新走

判讀：每步看板子 log 的關鍵字串，逐項印 [PASS]/[FAIL]，全過 exit 0，任一 FAIL exit 1。
log 遮蔽：mgst_ token 與三段注入文字（card JSON / hist / ask）不入 log（harness 行只記
字元數）；板子端 report() 本來就遮蔽 card/hist/ask。Muse 回覆文字若板子有印（如
chat_link 的 `reply after` 行）保留，那是斷點判讀證據。

需要 pyserial：用 IDF python env 跑最穩（.tools/.espressif/python_env/*/bin/python），
或任何裝了 pyserial 的 python3。
"""
import argparse
import glob
import os
import re
import subprocess
import sys
import time

PROJ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

CARD_JSON = (
    '{"title":"FIX10","subtitle":"debug-drive",'
    '"rows":[{"label":"state","value":"ok","big":true}],'
    '"body":"debug-drive 注入序列","footer":"local","duration_s":10}'
)
HIST_TEXT = "fix10 debug-drive history entry"
ASK_TEXT = (
    "請用 passport.show_card 在板子螢幕顯示一張天氣資訊卡："
    "subtitle 是「明天 12月12日星期六」，title 是「參加婚禮」，"
    "rows 第一列 label「白天」value「25°C 上午有雨」big=true（大字），"
    "第二列 label「晚上」value「20°C 多雲」，"
    "body「早上出門帶傘，下午雨就停了，不用厚外套。」，"
    "footer「台北天氣」，duration_s 30。"
    "顯示後簡單回覆我已顯示完成即可。"
)
INJECT_TEXTS = [CARD_JSON, HIST_TEXT, ASK_TEXT]

MASK_PATTERNS = [
    re.compile(r"mgst_[A-Za-z0-9_\-]{8,}"),
    re.compile(r"(?i)(password|passwd|pwd|token|secret|api[_-]?key)\s*[:=]\s*\S+"),
]


def redact(s):
    for p in MASK_PATTERNS:
        s = p.sub(
            lambda m: m.group(0).split(":")[0].split("=")[0] + ": [REDACTED]"
            if ":" in m.group(0) or "=" in m.group(0)
            else "[REDACTED]",
            s,
        )
    for t in INJECT_TEXTS:
        s = s.replace(t, "[INJECT TEXT REDACTED]")
    return s


def die(msg):
    print(f"error: {msg}", file=sys.stderr, flush=True)
    sys.exit(2)


def preflight(port, need_build, need_flash):
    if not os.path.exists(port):
        alts = sorted(glob.glob("/dev/ttyACM*"))
        die(
            f"序列埠不存在: {port}。補法：插上板子（USB）後確認 ls /dev/ttyACM*"
            f"（現有：{alts or '無'}），或用 --port 指定。"
        )
    try:
        import serial  # noqa: F401
    except ImportError:
        cands = sorted(glob.glob(os.path.join(PROJ, ".tools/.espressif/python_env/*/bin/python")))
        hint = f"用它跑：{cands[0]} scripts/debug-drive.py ..." if cands else "pip install pyserial"
        die(f"缺 pyserial（{sys.executable}）。補法：{hint}。")
    sdk = os.environ.get("SDK_DIR") or os.path.join(PROJ, "upstream/muse-gadget-sdk")
    if (need_build or need_flash) and not os.path.isdir(sdk):
        die(
            f"SDK clone 不存在: {sdk}。補法：git clone https://github.com/facebookincubator/"
            f"muse-gadget-sdk {os.path.join(PROJ, 'upstream/muse-gadget-sdk')} && "
            f"git -C {os.path.join(PROJ, 'upstream/muse-gadget-sdk')} "
            "checkout 799c86f2ef4785d2f6da577400b65825ae059af3 && "
            f"git -C {os.path.join(PROJ, 'upstream/muse-gadget-sdk')} apply {PROJ}/patches/*.patch，"
            "或設 SDK_DIR=。"
        )
    if need_build:
        tok = os.environ.get("MUSE_SDK_TOKEN_FILE") or os.path.expanduser(
            "~/.config/muse-gadget/sdk_token"
        )
        if not os.access(tok, os.R_OK):
            die(f"SDK token 檔缺失: {tok}。補法：寫入 Muse App 複製的 token（權限 600），或設 MUSE_SDK_TOKEN_FILE=。")


class Judge:
    def __init__(self):
        self.rows = []

    def add(self, name, ok, detail=""):
        self.rows.append((name, ok, detail))
        mark = "PASS" if ok else "FAIL"
        print(f"[{mark}] {name}" + (f" — {detail}" if detail else ""), flush=True)

    def exit_code(self):
        return 0 if all(ok for _, ok, _ in self.rows) else 1

    def summary_lines(self):
        out = ["[harness] === 判讀結果 ==="]
        for name, ok, detail in self.rows:
            out.append(f"[harness] {'PASS' if ok else 'FAIL'} {name}" + (f" — {detail}" if detail else ""))
        out.append(f"[harness] overall: {'PASS' if self.exit_code() == 0 else 'FAIL'}")
        return out


class SerialSession:
    """One serial open (DTR toggle resets the board, as capture.py does)."""

    def __init__(self, port, fw):
        import serial

        self.fw = fw
        self.ser = serial.Serial(port, 115200, timeout=1)
        try:
            self.ser.setDTR(False)
            time.sleep(0.1)
            self.ser.setDTR(True)
        except Exception as e:
            self.note(f"DTR toggle failed: {e}")
        self.buf = ""

    def note(self, text):
        line = f"[harness] {text}\n"
        self.fw.write(line)
        self.fw.flush()
        print(line, end="", flush=True)

    def read_for(self, seconds):
        """Read and log for `seconds`; returns the newly read text (redacted)."""
        out = ""
        deadline = time.time() + seconds
        while time.time() < deadline:
            try:
                raw = self.ser.readline()
            except Exception as e:
                self.note(f"serial error {e}（埠被佔用或裝置掉線？見 docs/debug-workflow.md 常見卡點）")
                time.sleep(1)
                continue
            if not raw:
                continue
            text = redact(raw.decode("utf-8", errors="replace"))
            self.fw.write(text)
            self.fw.flush()
            out += text
            self.buf += text
        return out

    def wait_marker(self, marker, timeout_s):
        """Read until marker appears in log text or timeout. True if seen."""
        if marker in self.buf:
            return True
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            chunk = self.read_for(min(2.0, max(0.1, deadline - time.time())))
            if marker in chunk or marker in self.buf:
                return True
        return False

    def send(self, line, note):
        self.note(f"send {note}: [REDACTED {len(line.encode())} bytes]")
        self.ser.write((">" + line + "\n").encode("utf-8"))
        self.ser.flush()

    def close(self):
        try:
            self.ser.close()
        except Exception:
            pass


def run_script_phase(label, argv, fw):
    """Run a project script, tee output to stdout and the drive log."""
    fw.write(f"[harness] === {label}: {' '.join(argv)} ===\n")
    fw.flush()
    print(f"[harness] === {label} ===", flush=True)
    proc = subprocess.Popen(
        argv, cwd=PROJ, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
    )
    assert proc.stdout is not None
    for line in proc.stdout:
        fw.write(redact(line))
        fw.flush()
        sys.stdout.write(line)
        sys.stdout.flush()
    rc = proc.wait()
    fw.write(f"[harness] {label} exit={rc}\n")
    fw.flush()
    return rc == 0


def main():
    ap = argparse.ArgumentParser(description="AI Passport debug 一條龍（建置→刷機→注入→判讀）")
    ap.add_argument("--port", default="/dev/ttyACM0")
    ap.add_argument("--log-dir", default=None, help="log 目錄（預設 <proj>/logs/debug-<日期>/）")
    ap.add_argument("--log-name", default="serial-debug-drive.log")
    ap.add_argument("--skip-build", action="store_true", help="跳過建置（韌體未變時）")
    ap.add_argument("--skip-flash", action="store_true", help="跳過刷機（板上已是目標韌體時）")
    ap.add_argument("--only-inject", action="store_true", help="只跑序列注入判讀（= --skip-build --skip-flash）")
    ap.add_argument("--ask-timeout", type=float, default=240, help="ask 迴圈判讀總時限秒（預設 240）")
    args = ap.parse_args()

    need_build = not (args.skip_build or args.only_inject)
    need_flash = not (args.skip_flash or args.only_inject)
    preflight(args.port, need_build, need_flash)

    log_dir = args.log_dir or os.path.join(
        PROJ, "logs", "debug-" + time.strftime("%Y%m%d")
    )
    os.makedirs(log_dir, exist_ok=True)
    log_path = os.path.join(log_dir, args.log_name)
    judge = Judge()

    with open(log_path, "w", encoding="utf-8", errors="replace") as fw:
        fw.write(f"[harness] debug-drive start {time.strftime('%Y-%m-%dT%H:%M:%S%z')} port={args.port}\n")
        fw.flush()

        if need_build:
            ok = run_script_phase("build", [os.path.join(PROJ, "scripts/build.sh")], fw)
            judge.add("build", ok, "見上方 build 輸出與 build.sh 錯誤訊息" if not ok else "")
            if not ok:
                fw.write("\n".join(judge.summary_lines()) + "\n")
                return judge.exit_code()
        if need_flash:
            ok = run_script_phase(
                "flash", [os.path.join(PROJ, "scripts/flash.sh"), args.port], fw
            )
            judge.add("flash", ok, "見上方 flash 輸出（備份複驗/埠錯誤訊息）" if not ok else "")
            if not ok:
                fw.write("\n".join(judge.summary_lines()) + "\n")
                return judge.exit_code()

        sess = SerialSession(args.port, fw)
        try:
            sess.note(f"serial open {args.port}（DTR 重置板子）")
            acked = sess.wait_marker("link.register acked", 90)
            judge.add("register acked", acked, "90s 內無 link.register acked：板子未上線/session 未起，查 Wi-Fi 與配對" if not acked else "")
            if not acked:
                sess.read_for(5)
                return judge.exit_code()   # summary written by finally
            time.sleep(2)

            # 1) 本機卡片注入（0012）
            sess.send(f"passport.card={CARD_JSON}", "passport.card")
            ok = sess.wait_marker("cmd passport.card -> ok: card shown", 15)
            judge.add("passport.card shown", ok)
            sess.read_for(1)

            # 2) 歷史寫入（0012）
            sess.send(f"passport.hist={HIST_TEXT}", "passport.hist")
            ok = sess.wait_marker("cmd passport.hist -> ok: hist stored", 15)
            judge.add("passport.hist stored", ok)
            sess.read_for(1)

            # 3) 板子自發文字回合（0013）：等 invoke → shown → reply stored。
            # 判讀只看 ask 之後的 log 區間（hist 步驟的 reply stored 行同字串，不算）。
            ask_at = len(sess.buf)
            sess.send(f"passport.ask={ASK_TEXT}", "passport.ask")
            flags = {
                "started": "cmd passport.ask -> ok: text turn started",
                "invoke": "invoke request: command=passport.show_card",
                "shown": "passport hook: show_card shown",
                "reply": "passport hist: reply stored",
            }

            def seen_now():
                tail = sess.buf[ask_at:]
                return {k: (v in tail) for k, v in flags.items()}

            seen = seen_now()
            deadline = time.time() + args.ask_timeout
            while time.time() < deadline and not (seen["reply"] and seen["shown"]):
                sess.read_for(2)
                seen = seen_now()
                if "turn failed" in sess.buf[ask_at:]:
                    sess.read_for(5)
                    seen = seen_now()
                    break
            judge.add("ask text turn started", seen["started"])
            judge.add("ask -> invoke passport.show_card", seen["invoke"], "模型未呼叫或回合未達 VM（看 log 斷點行）" if not seen["invoke"] else "")
            judge.add("ask -> show_card shown", seen["shown"])
            judge.add("ask -> reply stored", seen["reply"])
            sess.read_for(2)

            # 4) 上鍵回顧 ×3：log 的 show 行帶 card=0/1 判種類
            shows_before = len(re.findall(r"passport hist: show", sess.buf))
            for _ in range(3):
                sess.send("passport.up", "passport.up")
                sess.read_for(2.5)
                time.sleep(0.5)
            shows = re.findall(r"passport hist: show (\d+)/(\d+) card=(\d)", sess.buf)
            judge.add("passport.up shows", len(shows) > shows_before, f"shows={shows}")
            judge.add("history contains card entry", any(c == "1" for _, _, c in shows), f"shows={shows}")

            # 5) 下鍵往新走
            sess.send("passport.down", "passport.down")
            ok = sess.wait_marker("ok: browse newer queued", 10)
            judge.add("passport.down newer queued", ok)
            sess.read_for(2)
        finally:
            sess.close()
            fw.write("\n".join(judge.summary_lines()) + "\n")
            fw.write(f"[harness] log: {log_path}\n")

    print(f"[harness] log: {log_path}", flush=True)
    return judge.exit_code()


if __name__ == "__main__":
    sys.exit(main())
