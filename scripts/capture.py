#!/usr/bin/env python3
"""被動抓 ESP32-C3 serial log（raw + 遮蔽版各一份）。

用法: capture.py [port] [seconds] [out_raw] [out_redacted]
預設: /dev/ttyACM0, 70 秒, ./serial-raw.log, ./serial-redacted.log

需要 pyserial。IDF 的 python 環境已帶 pyserial，例如
boss-desk gadget-check/tools/.espressif/python_env/idf6.0_py3.14_env/bin/python。

注意：開 port 後的 DTR 切換常會重置 USB-JTAG 裝置，log 從開機看起，屬預期；
閒置驗證看 link.register acked 與 heartbeat 即可。
"""
import re
import serial
import sys
import time

port = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyACM0"
duration = float(sys.argv[2]) if len(sys.argv) > 2 else 70
out_raw = sys.argv[3] if len(sys.argv) > 3 else "serial-raw.log"
out_red = sys.argv[4] if len(sys.argv) > 4 else "serial-redacted.log"

patterns = [
    re.compile(r"mgst_[A-Za-z0-9_\-]{8,}"),
    re.compile(r"(?i)(password|passwd|pwd|token|secret|api[_-]?key)\s*[:=]\s*\S+"),
]


def redact(s):
    for p in patterns:
        s = p.sub(
            lambda m: m.group(0).split(":")[0].split("=")[0] + ": [REDACTED]"
            if ":" in m.group(0) or "=" in m.group(0)
            else "[REDACTED]",
            s,
        )
    s = re.sub(r"(SDK token:\s*)\S+", r"\1[REDACTED-len-only]", s)
    return s


start = time.time()
with open(out_raw, "ab") as fr, open(out_red, "w", encoding="utf-8", errors="replace") as fw:
    ser = serial.Serial(port, 115200, timeout=1)
    try:
        ser.setDTR(False)
        time.sleep(0.1)
        ser.setDTR(True)
    except Exception as e:
        fw.write(f"[capture] DTR toggle failed: {e}\n")
    fw.write(
        f"[capture] start port open at {time.strftime('%Y-%m-%dT%H:%M:%S%z')} duration={duration}s\n"
    )
    fw.flush()
    print(f"[capture] opened {port}, capturing {duration}s ...", flush=True)
    while time.time() - start < duration:
        try:
            line = ser.readline()
        except serial.SerialException as e:
            msg = f"\n[capture] serial error {e} at {time.strftime('%T')}\n"
            fw.write(msg)
            fw.flush()
            print(msg, flush=True)
            time.sleep(1)
            continue
        if line:
            fr.write(line)
            fr.flush()
            text = line.decode("utf-8", errors="replace")
            fw.write(redact(text))
            fw.flush()
            sys.stdout.write(redact(text))
            sys.stdout.flush()
    fw.write(f"[capture] end at {time.strftime('%Y-%m-%dT%H:%M:%S%z')}\n")
    print("[capture] done", flush=True)
