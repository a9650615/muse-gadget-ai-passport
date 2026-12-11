#!/usr/bin/env python3
"""Local-only check for patch 0015 (reply options-widget native display).

Opens the wired console, waits for register acked, then sends three
passport.widget= payloads (the serial-only debug seam in muse_ble.c ->
muse_hatch_widget_inject -> parse_row -> capture -> card show). No chat
turn is started and nothing is sent to the cloud. Payloads are replaced
by byte counts in the log; board-side report() masks passport.widget too.

Cases:
  1. kind=option widget, marker inside title/display_text -> card shown,
     captured/shown title carries no [[hatch_widget marker.
  2. kind=image widget -> refused, no new "widget card shown" line.
  3. kind=option without title -> card shown with display_text as title.
"""
import glob
import os
import sys
import time

PORT = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyACM0"
LOG = os.environ.get(
    "WIDGET_CHECK_LOG",
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "logs", "serial-widget-check.log"),
)

PAYLOADS = [
    '{"message_id":"local-test-1","display_text":"要帶傘嗎 [[hatch_widget:w1]]",'
    '"widgets":[{"kind":"option","widget_id":"w1",'
    '"title":"要帶傘嗎？[[hatch_widget:w1]]",'
    '"data":{"options":["帶傘出門","不帶傘","先看天氣再決定"]}}]}',
    '{"message_id":"local-test-2","widgets":[{"kind":"image",'
    '"data":{"options":["x"]}}]}',
    '{"message_id":"local-test-3","display_text":"午餐吃什麼？",'
    '"widgets":[{"kind":"option","data":{"options":["麵","飯"]}}]}',
]


def main():
    import serial

    rows = []

    def judge(name, ok, detail=""):
        rows.append((name, ok))
        print(f"[{'PASS' if ok else 'FAIL'}] {name}" + (f" — {detail}" if detail else ""), flush=True)

    os.makedirs(os.path.dirname(os.path.abspath(LOG)), exist_ok=True)
    with open(LOG, "w", encoding="utf-8", errors="replace") as fw:
        def note(s):
            fw.write(f"[check] {s}\n")
            fw.flush()
            print(f"[check] {s}", flush=True)

        def redact(s):
            for p in PAYLOADS:
                s = s.replace(p, f"[PAYLOAD {len(p.encode())}B]")
            return s

        ser = serial.Serial(PORT, 115200, timeout=1)
        ser.setDTR(False)
        time.sleep(0.1)
        ser.setDTR(True)
        buf = ""

        def read_for(seconds):
            nonlocal buf
            out = ""
            end = time.time() + seconds
            while time.time() < end:
                raw = ser.readline()
                if not raw:
                    continue
                text = redact(raw.decode("utf-8", errors="replace"))
                fw.write(text)
                fw.flush()
                out += text
                buf += text
            return out

        def wait(marker, timeout_s, after=0):
            # marker must appear at or after buf offset `after` (an earlier
            # case may have produced the same line already)
            if marker in buf[after:]:
                return True
            end = time.time() + timeout_s
            while time.time() < end:
                read_for(min(2.0, max(0.1, end - time.time())))
                if marker in buf[after:]:
                    return True
            return False

        def send(payload, label):
            note(f"send {label}: [REDACTED {len(payload.encode())} bytes]")
            ser.write((">passport.widget=" + payload + "\n").encode("utf-8"))
            ser.flush()

        try:
            ok = wait("link.register acked", 90)
            judge("register acked", ok)
            if not ok:
                return 1
            time.sleep(2)

            # case 1: option widget, marker in title
            at = len(buf)
            send(PAYLOADS[0], "case1 option+marker")
            ok = wait("cmd passport.widget -> ok: widget card shown", 20, at)
            seg = buf[at:]
            judge("case1 card shown cmd ok", ok)
            judge("case1 captured 3/3", "widget captured: options=3/3" in seg)
            judge("case1 shown title cleaned",
                  "widget card shown options=3 total=3 title=要帶傘嗎？" in seg
                  and "hatch_widget" not in seg.split("widget card shown")[-1].splitlines()[0])
            read_for(1)

            # case 2: non-option widget refused
            at = len(buf)
            send(PAYLOADS[1], "case2 kind=image")
            ok = wait("cmd passport.widget -> error: widget inject failed", 20, at)
            seg = buf[at:]
            judge("case2 refused cmd", ok)
            judge("case2 no card shown", "widget card shown" not in seg)
            read_for(1)

            # case 3: no widget title -> display_text fallback
            at = len(buf)
            send(PAYLOADS[2], "case3 fallback title")
            ok = wait("cmd passport.widget -> ok: widget card shown", 20, at)
            seg = buf[at:]
            judge("case3 card shown cmd ok", ok)
            judge("case3 fallback title from display_text",
                  "widget card shown options=2 total=2 title=午餐吃什麼？" in seg)
            read_for(2)
        finally:
            ser.close()
            fw.write("[check] === summary ===\n")
            for name, ok in rows:
                fw.write(f"[check] {'PASS' if ok else 'FAIL'} {name}\n")
    return 0 if rows and all(ok for _, ok in rows) else 1


if __name__ == "__main__":
    sys.exit(main())
