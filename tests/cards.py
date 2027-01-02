#!/usr/bin/env python3
"""Cards that come by themselves, and what else the app does with agents:
tests/cards.py gmux.app. The agents of reply.py, and an app that believes to be
in front (GMUX_TEST=cards)."""
import os, shutil, signal, subprocess, sys, time
import reply
from reply import DIR, ENV, HOME, gmux, put, start, wait

APP = os.path.abspath(sys.argv[1]) + "/Contents/MacOS"
reply.home()
os.makedirs(HOME + "/repo/src"); os.makedirs(HOME + "/repo/.git"); os.makedirs(HOME + "/repo/Bad.app/Contents"); os.makedirs(HOME + "/.config/ghostty")
put("repo/src/a.rs", "fn main() {}\n"); put("repo/run.command", "#!/bin/sh\ntouch /tmp/no\n"); os.mkfifo(HOME + "/repo/pipe"); put(".config/ghostty/config", "background-opacity = 0.8\n")
app = None
try:
    gmux("edit", '{"op":"add_space","name":"Lab"}')
    for i, n in enumerate(("one", "two", "three", "far")): start(n, "It is all done and pushed.", i + 1, *(["--space", "Lab"] if n == "far" else []))
    gmux("new", "-n", "notes", "-C", "/tmp")
    for n in ("one", "two", "three", "far"): gmux("seen", n)
    with open(DIR + "/out", "w") as out, open(DIR + "/err", "w") as err:
        app = subprocess.Popen([APP + "/gmux-app"], stdout=out, stderr=err, env={**ENV, "GMUX_TEST": "cards", "GMUX_HOME": HOME, "XDG_CONFIG_HOME": HOME + "/.config"})
    end = time.time() + 150
    while time.time() < end and app.poll() is None and "\ncards: " not in open(DIR + "/out").read(): time.sleep(0.3)
    text = open(DIR + "/out").read(); last = text.strip().split("\n")[-1]
    if "-v" in sys.argv: print(text)
    else: print("\n".join(l for l in text.split("\n") if l.startswith(("BAD", "told"))))
    print(last if last.startswith("cards:") else "cards: did not finish\n" + text[-600:] + open(DIR + "/err").read()[-600:])
    ok = last.startswith("cards: all")
finally:
    if app: app.kill(); app.wait()
    subprocess.run([reply.BIN, "kill", "--all"], env=ENV, capture_output=True); time.sleep(0.7)
    subprocess.run([reply.BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
sys.exit(not ok)
