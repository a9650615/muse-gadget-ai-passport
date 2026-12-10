#!/usr/bin/env python3
"""被動讀 ESP32 serial log 到檔案。用法: capture.py <port> <seconds> <outfile>
注意：打開 USB-JTAG 序列埠可能觸發裝置重啟（見開機 log 起點），功能上無妨。
直接寫檔、不經 stdout 管線，避免管線阻塞丟 log。"""
import serial
import sys
import time

port = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyACM0"
seconds = float(sys.argv[2]) if len(sys.argv) > 2 else 120
outfile = sys.argv[3] if len(sys.argv) > 3 else "serial-capture.log"

s = serial.Serial(port, 115200, timeout=1)
s.dtr = False
s.rts = False
n = 0
end = time.time() + seconds
with open(outfile, "wb") as f:
    while time.time() < end:
        chunk = s.read(4096)
        if chunk:
            f.write(chunk)
            f.flush()
            n += len(chunk)
print(f"captured {n} bytes -> {outfile}")
