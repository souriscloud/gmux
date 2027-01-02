#!/usr/bin/env python3
"""The record of what gmux costs: health.py [path/to/gmux.app]"""
import json, os, re, shutil, signal, subprocess, sys, tempfile, time
APP = os.path.abspath(sys.argv[1]) + "/Contents/MacOS/" if len(sys.argv) > 1 else None
BIN = APP + "gmux" if APP else os.path.join(os.path.dirname(os.path.abspath(__file__)), "../target/release/gmux")
DIR = tempfile.mkdtemp(prefix="gmux-h-", dir="/tmp")
os.environ["PATH"] = ":".join(p for p in os.environ["PATH"].split(":") if "gmux.app" not in p)
ENV = {**{k: v for k, v in os.environ.items() if not k.startswith("GMUX_")}, "GMUX_SOCKET": DIR + "/s.sock", "GMUX_STATS_EVERY": "1"}


def gmux(*a):
    r = subprocess.run([BIN, *a], env=ENV, capture_output=True, text=True, timeout=30)
    assert r.returncode == 0, (a, r.stderr)
    return r.stdout.strip()


def wait(f, what, secs=15):
    end = time.time() + secs
    while not f():
        assert time.time() < end, what
        time.sleep(.05)


def stats(): return json.loads(gmux("stats", "--json"))
def lines(name): return open(f"{DIR}/s.{name}").read().splitlines() if os.path.exists(f"{DIR}/s.{name}") else []
def last(): return json.loads(lines("stats")[-1])


def record():
    secret = "/tmp/" + os.path.basename(DIR) + "-private-place"; os.mkdir(secret)
    try:
        gmux("new", "-n", "hushhush", "-C", secret, "--", "/bin/sh", "-c", "head -c 30000000 /dev/zero | tr '\\0' x; exec sleep 99")
        wait(lambda: sum(json.loads(l)["output"] for l in lines("stats")) >= 30_000_000, "the output is not counted")
        s = stats(); day = s["days"][0]
        assert s["sessions"] == 1 and set(s["mb"]) == {"service", "keeper"} and 1 < s["mb"]["service"] < 200, s
        assert day["parts"]["service"]["cpu_percent"] > 0 and 0 < day["awake_s"] < 60, day
        # The same as the system says.
        pid = json.loads(gmux("status"))["pid"]
        def real():
            f = re.search(r"phys_footprint: ([\d.]+) (KB|MB)", subprocess.run(["footprint", str(pid)], capture_output=True, text=True).stdout)
            return float(f[1]) * (1.048576 if f[2] == "MB" else .001024)
        # It gives back what the output took between the two looks.
        wait(lambda: abs(stats()["mb"]["service"] - real()) < 3, "not what the system says")
        # Takeover, and a service that dies.
        gmux("restart"); wait(lambda: any("gave 1 sessions" in l for l in lines("log")), lines("log"))
        new = json.loads(gmux("status"))["pid"]; assert new != pid
        os.kill(new, signal.SIGKILL); wait(lambda: any("trouble" in l for l in lines("log")), lines("log"))
        wait(lambda: sum("started, 1 sessions" in l for l in lines("log")) == 2, "it does not say that it started")
        out = gmux("stats"); assert "WHAT HAPPENED LAST" in out and "service" in out, out
        # Nothing of the person's, and for nobody else.
        for f in "stats", "log":
            text = "\n".join(lines(f)); assert "hushhush" not in text and "private-place" not in text and "xxxx" not in text, text[-500:]
            assert os.stat(f"{DIR}/s.{f}").st_mode & 0o777 == 0o600
        # It can be switched off.
        gmux("option", "stats", "off"); time.sleep(1.2); n = len(lines("stats")), len(lines("log")); time.sleep(2.5)
        assert n == (len(lines("stats")), len(lines("log"))), "goes on though it is off"
        gmux("option", "stats", "on"); wait(lambda: len(lines("stats")) > n[0], "does not go on")
        # Files that are full make room; what makes no sense is passed over.
        with open(DIR + "/s.stats", "a") as f: f.write("nonsense\n" + ("x" * 999 + "\n") * 4300)
        wait(lambda: os.path.exists(DIR + "/s.stats.old") and lines("stats"), "a full file stays"); assert stats()["days"][0]["awake_s"] > 0
        print("ok  numbers, events, nothing private, switch, size")
    finally: shutil.rmtree(secret, ignore_errors=True)


def window():
    p = subprocess.Popen([APP + "gmux-app"], env={**ENV, "GMUX_TEST": "stall"}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        wait(lambda: any(f"app {p.pid} is there" in l for l in lines("log")), lines("log"))
        wait(lambda: last()["parts"].get("app", {}).get("mb", 0) > 10 and "windows" in last()["parts"], "the app is not in it")
        wait(lambda: any("stood still for" in l for l in lines("log")), "a standstill is not seen")
        ms = [int(re.search(r"for (\d+) ms", l)[1]) for l in lines("log") if "stood still" in l]; assert any(550 < m < 900 for m in ms), ms
        wait(lambda: stats()["days"][0]["longest_ms"] >= 550, stats())
    finally: p.kill(); p.wait()
    wait(lambda: any(f"app {p.pid} has gone" in l for l in lines("log")), lines("log"))
    print("ok  the window: memory, standstills, end")


if __name__ == "__main__":
    try:
        record()
        if APP: window()
    finally:
        subprocess.run([BIN, "stop"], env=ENV, capture_output=True); shutil.rmtree(DIR, ignore_errors=True)
