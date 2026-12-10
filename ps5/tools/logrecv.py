#!/usr/bin/env python3
"""Receives the diag title's UDP log on the Mac: prints each line and keeps it in logs/.
Usage: tools/logrecv.py [port]   (default 9930; the diag title sends to MM2_LOG_HOST, the game to game.conf's log_host)"""
import datetime, os, socket, sys

port = int(sys.argv[1]) if len(sys.argv) > 1 else 9930
logs = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "logs")
os.makedirs(logs, exist_ok=True)
path = os.path.join(logs, datetime.datetime.now().strftime("diag-%Y%m%d-%H%M%S.log"))
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.bind(("0.0.0.0", port))
print(f"listening on UDP {port}, writing {path}", flush=True)
expected = 0
with open(path, "a", encoding="utf-8") as out:
    while True:
        data, addr = sock.recvfrom(65535)
        text = data.decode("utf-8", "replace")
        for line in text.splitlines():
            seq, _, rest = line.partition(" ")
            if seq.isdigit():
                n = int(seq)
                if n > expected:
                    gap = f"!!! {n - expected} line(s) lost before {n}"
                    print(gap, flush=True); out.write(gap + "\n")
                expected = n + 1
                line = rest
            print(line, flush=True)
            out.write(line + "\n"); out.flush()
