#!/usr/bin/env python3
"""What is seen through the terminals, if the person's Ghostty is see-through:
never two of them through each other, never a hole: tests/glass.py gmux.app [-v]
Its windows lie behind all others, but are seen through see-through ones. A
picture every 25 ms or so: what is shorter can be missed."""
import json, os, shutil, subprocess, sys, time
import e2e
e2e.BIN = os.path.abspath(sys.argv[1]) + "/Contents/MacOS/gmux"
from e2e import BIN, DIR, ENV, gmux, wait

loud, bad, app, eye = "-v" in sys.argv, 0, None, None
HOME = DIR + "/home"; os.makedirs(HOME + "/.config/ghostty")
open(HOME + "/.config/ghostty/config", "w").write(os.environ.get("GMUX_TEST_GLASS", "background = 000000\nbackground-opacity = 0.5\nbackground-blur = 20\n"))
ENV.update(XDG_CONFIG_HOME=HOME + "/.config", HOME=HOME, SHELL="/bin/bash", GMUX_PATIENCE="0.5")


def new(n, *more): return gmux("new", "-n", n, "-C", "/tmp", *more, "--", "/bin/sh", "-c", f"printf 'this is {n}'; exec sleep 999")
def look(): return [(float(t), *map(int, v)) for t, *v in (l.split() for l in open(DIR + "/seen").read().split("\n")[:-1] if l.count(" ") == 4)]


def check(name, ok, what):
    global bad
    bad += not ok
    if loud or not ok: print("ok " if ok else "BAD", name, what)


def through(name, do, secs=0.9):
    """All that is seen from before to after, in milliseconds: always the same."""
    t = time.time() - 0.1; do(); time.sleep(secs)
    runs = []
    for at, *now in (x for x in look() if x[0] >= t):
        now = now[:2] + now[3:]
        if not runs or runs[-1][1] != now: runs.append([at, now])
    steps = [(round((at - t) * 1000), v) for at, v in runs]
    check(name, steps and all(abs(v[0] - usual) <= 3 and abs(v[1] - usual) <= 3 and v[2] < 3 for _, v in steps), steps)


def blurred(name):
    eye.stdin.write("stripes\n"); eye.stdin.flush(); time.sleep(0.5)
    c = look()[-1][3]
    check(name, c < 8, f"stripes {c}")
    eye.stdin.write("plain\n"); eye.stdin.flush(); time.sleep(0.4)


def ui(*a): gmux("app", *a)
try:
    subprocess.run(["swiftc", "-O", "-o", DIR + "/glass", os.path.dirname(os.path.abspath(__file__)) + "/glass.swift"], check=True)
    a = new("a"); b = new("b", "--split", a); c = new("c"); d = new("d"); e = new("e")
    with open(DIR + "/err", "w") as err: app = subprocess.Popen([os.path.dirname(BIN) + "/gmux-app"], stdout=err, stderr=err, env={**ENV, "GMUX_TEST": "glass"})
    def state():
        r = subprocess.run([BIN, "app", "state"], env=ENV, capture_output=True, text=True)
        return json.loads(r.stdout) if r.returncode == 0 else {}
    wait(lambda: state().get("window", {}).get("visible") and state().get("sessions"), "no window"); ui("select", c); time.sleep(1)
    with open(DIR + "/seen", "w") as seen: eye = subprocess.Popen([DIR + "/glass", str(state()["window"]["number"])], stdin=subprocess.PIPE, stdout=seen, text=True)
    wait(lambda: len(look()) > 20, "nothing seen"); time.sleep(0.5)
    _, usual, right, *_ = look()[-1]
    check("see-through", usual == right and 30 < usual < 120, (usual, right))
    blurred("blur")
    through("a tab not seen yet", lambda: ui("select", d))
    through("back to one that is ready", lambda: ui("select", c))
    through("a split not seen yet", lambda: ui("select", a))
    through("away from a split", lambda: ui("select", c))
    time.sleep(1.2)     # one part of it is kept
    through("a split with one part ready", lambda: ui("select", a))
    ui("select", c); time.sleep(1)
    through("another one beside it", lambda: gmux("edit", json.dumps({"op": "join", "session": int(d), "with": int(c), "down": False, "before": False})))
    through("bigger", lambda: ui("zoom", "on")); through("smaller", lambda: ui("zoom", "off"))
    f = state()["window"]; x, y, w, h = (int(f[k]) for k in ("x", "y", "width", "height"))
    def sizes():
        for i in range(12): ui("frame", str(x), str(y), str(w - i * 6), str(h - i * 4))
    through("the window gets smaller", sizes)
    def back(): ui("frame", str(x), str(y), str(w), str(h)); ui("select", e)
    ui("select", e); time.sleep(0.5); ui("select", c); time.sleep(0.4)
    through("another size, and a tab from before", back)
    def larger():
        for i in range(12): ui("frame", str(x), str(y), str(w - 66 + i * 6), str(h - 44 + i * 4))
    through("the window gets larger", larger)
    ui("hide"); time.sleep(1); ui("show"); time.sleep(1)
    blurred("blur after closing")
    through("after closing", lambda: ui("select", e))
    print(f"glass: {'all right' if not bad else str(bad) + ' wrong'}, {len(look())} pictures")
finally:
    for p in (eye, app):
        if p: p.kill(); p.wait()
    subprocess.run([BIN, "kill", "--all"], env=ENV, capture_output=True); time.sleep(0.7)
    subprocess.run([BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
sys.exit(bad > 0)
