#!/usr/bin/env python3
"""Looks for leaks in the app: soak-app.py path/to/gmux.app [kind ...]"""
import json, os, re, shutil, subprocess, sys, tempfile, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
APP = os.path.abspath(sys.argv[1]) + "/Contents/MacOS/"
os.environ["GMUX_BIN"] = APP + "gmux"
import soak

KINDS = ["tabs", "palette", "peek", "style", "resize", "search", "output", "world", "churn"]
ROUNDS, SECS = soak.ROUNDS, soak.SECS

def classes(pid):
    """How many there are of each of our own classes, and of some costly ones."""
    t = subprocess.run(["heap", str(pid)], capture_output=True, text=True).stdout
    r = {}
    for l in t.splitlines():
        m = re.match(r"\s*(\d+)\s+(\d+)\s+[\d.]+\s+(.+?)\s{2,}", l + "  ")
        if m: r[m[3]] = r.get(m[3], 0) + int(m[1])
    return r

def run(kind):
    s = soak.Soak("app")
    loud = kind == "output"
    for i in range(12 if kind == "tabs" else 4):
        s.new(f"t{i}", "/bin/bash", "-c", "while :; do seq 1 3000; ls -lR /usr/share/man/man1 | head -500; done" if loud else "seq 1 5000; exec sleep 9999")
    env = {**s.env, "GMUX_TEST": "soak", "GMUX_SOAK": kind, "ROUNDS": str(ROUNDS), "SECS": str(SECS)}
    out = open(s.dir + "/out", "w")
    p = subprocess.Popen([APP + "gmux-app"], env=env, stdout=out, stderr=subprocess.DEVNULL)
    stop = threading.Event()
    def outside():
        l, i = soak.Link(s.path), 0
        ids = [str(x["id"]) for x in l.ask("list")["sessions"]]
        while not stop.is_set():
            i += 1
            if kind == "world": l.ask("rename", session=ids[i % 4], name=f"n{i}"); time.sleep(0.003)
            elif kind == "churn":
                a = s.new(f"c{i}", "/bin/sh", "-c", "seq 1 500; exec sleep 99"); time.sleep(0.35); l.ask("kill", sessions=[a])
            else: return
    t = threading.Thread(target=outside); t.start()
    def seen(): return [l.split()[1:] for l in open(s.dir + "/out") if l.startswith("held")]
    end, mid = time.time() + 12 + ROUNDS * (SECS + 1), None
    while len(seen()) <= ROUNDS and time.time() < end and p.poll() is None:
        if mid is None and len(seen()) > ROUNDS // 2: mid = classes(p.pid)
        time.sleep(0.2)
    last, v = classes(p.pid), seen()
    ok = p.poll() is None and len(v) == ROUNDS + 1
    if not ok: print(f"BAD   {kind}: ended {p.poll()} after {len(v)} looks")
    else:
        mb, files, threads = [float(x[0]) for x in v], [int(x[1]) for x in v], [int(x[2]) for x in v]
        h = len(mb) // 2
        ok = not (min(mb[h + 1:]) - max(mb[1:h + 1]) > max(1, 0.02 * mb[h]) or files[-1] > files[h] + 4 or threads[-1] > threads[h] + 6)
        more = {c: (mid.get(c, 0), n) for c, n in last.items() if n > mid.get(c, 0) + max(60, 0.25 * mid.get(c, 0))}
        ours = {c: n for c, n in last.items() if re.search(r"TerminalView|\bPane\b|gmux.*Page|PaneBar|Header|SideRow", c)}
        print(f"{'ok   ' if ok else 'GROWS'} {kind:<8} {v[-1][4]:>5} steps  MB/terminals {' '.join(x[0] + '/' + x[3] for x in v)} | files {files[0]}→{files[h]}→{files[-1]} threads {threads[0]}→{threads[h]}→{threads[-1]}\n        more of: {dict(sorted(more.items(), key=lambda x: x[1][0] - x[1][1])[:7])}", flush=True)
    stop.set(); t.join()
    if os.environ.get("LEAKS"):
        r = subprocess.run(["leaks", str(p.pid)], capture_output=True, text=True).stdout
        print("       ", *re.findall(r"Process \d+: (\d+ leaks for \d+ total leaked bytes)", r))
        open(f"/tmp/gmux-leaks-{kind}.txt", "w").write(r)
    p.kill(); p.wait()
    subprocess.run([APP + "gmux", "kill", "--all"], env=s.env); time.sleep(.5)
    subprocess.run([APP + "gmux", "stop"], env=s.env)
    shutil.rmtree(s.dir, ignore_errors=True)
    return ok

if __name__ == "__main__":
    kids = []
    for k in sys.argv[2:] or KINDS:
        p = os.fork()
        if p == 0: os._exit(0 if run(k) else 1)
        kids.append(p)
    sys.exit(max(os.waitstatus_to_exitcode(os.waitpid(p, 0)[1]) for p in kids))
