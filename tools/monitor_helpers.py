#!/usr/bin/env python3
"""Passive monitor: log when LINE's helpers open/close video cache files and
when LINE's main app connects to them. Changes nothing."""
import json, os, subprocess, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import procfds

OUT = sys.argv[1]
BASE = "/Applications/LINE.app/Contents/XPCServices/"
HELPERS = {n: f"{BASE}LINE.{n}.xpc/Contents/MacOS/LINE.{n}" for n in
           ("MediaService", "SeekPreviewService", "VideoPreviewService.0", "VideoPreviewService.1")}
CACHE = os.path.expanduser(
    "~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/Real/Library/Data/Caches/lmv")

def log(msg):
    t = time.time()
    with open(OUT, "a") as f:
        f.write(f"{time.strftime('%H:%M:%S', time.localtime(t))}.{int(t*1000)%1000:03d} {msg}\n")

def short(p): return os.path.basename(p)[:16]

def events():
    pred = ('(process == "LINE" AND eventMessage CONTAINS "activating connection" AND '
            'eventMessage CONTAINS "name=LINE.") OR '
            '(process == "LINE.MediaService" AND eventMessage CONTAINS "create requested")')
    p = subprocess.Popen(["/usr/bin/log", "stream", "--style", "ndjson", "--predicate", pred],
                         stdout=subprocess.PIPE, text=True)
    for line in p.stdout:
        try: ev = json.loads(line)
        except ValueError: continue
        m = ev.get("eventMessage", "")
        if "create requested" in m:
            log(f"   [log] MediaService pid={ev.get('processID')} create requested")
        elif "name=LINE." in m:
            log(f"   [log] LINE connects to {m.split('name=')[-1].split()[0]}")

def main():
    log("monitor started")
    threading.Thread(target=events, daemon=True).start()
    prev = {}; prev_files = None
    while True:
        cur = {}
        for name, exe in HELPERS.items():
            for pid in procfds.pids_for_executable(exe):
                cur[(name, pid)] = frozenset(p for p in procfds.open_paths(pid) if "/Caches/lmv/" in p)
        for k in cur.keys() | prev.keys():
            a, b = prev.get(k), cur.get(k)
            if a is None: log(f"{k[0]} pid={k[1]} started")
            elif b is None: log(f"{k[0]} pid={k[1]} exited"); continue
            if b is None: continue
            for p in b - (a or frozenset()): log(f"{k[0]} opened {short(p)}")
            for p in (a or frozenset()) - b: log(f"{k[0]} closed {short(p)}")
        files = set()
        for r, _, fs in os.walk(CACHE): files |= {os.path.join(r, n) for n in fs}
        if prev_files is not None:
            for p in files - prev_files: log(f"cache: new file {short(p)}")
        prev, prev_files = cur, files
        time.sleep(0.005)

if __name__ == "__main__":
    main()
