#!/usr/bin/env python3
"""The Overview and who asks 1Password, in the app, with the agents of reply.py:
tests/overview.py gmux.app [-v] [folder for pictures]."""
import json, os, shutil, subprocess, sys, time
import limits, reply
from reply import DIR, ENV, HOME, ID, get, gmux, put, start, wait

APP = os.path.abspath(sys.argv[1]) + "/Contents/MacOS"
shots = next((a for a in sys.argv[2:] if a != "-v"), None)
app = None
limits.home()
try:
    for n in ("Client Work", "Lab"): gmux("edit", json.dumps({"op": "add_space", "name": n, "icon": "briefcase.fill" if n != "Lab" else "🧪", "color": "orange" if n != "Lab" else "green"}))
    now = int(time.time())
    a = start("ship", "All tests pass on both machines.\\n\\nShall I push it to the main branch?", 1)
    b = start("guide", "The guide is written and checked. It has nine pages now, each with one picture, and the old one redirects to it. Two links led nowhere, so I took them out and wrote down which. Nothing else needs you here.", 2)
    c = start("api", "Half of the rules are in place.", 3, "--space", "Client Work")
    d = start("secret", "The plan for the party is ready.", 4)
    e = start("deploy", "It is all done.", 5, "--space", "Lab")
    f = start("busy", "I am looking at the cart first.", 6)
    gmux("new", "-n", "notes", "-C", "/tmp"); gmux("new", "-n", "logs", "-C", "/tmp", "--space", "Lab")
    gmux("edit", json.dumps({"op": "set", "id": limits.tab(d), "private": True}))
    limits.hit(c, 3, "⏺ Half of the rules are in place.\n\nUsage limit reached · limit resets 3:45pm\n  Continuing automatically at 3:45pm · esc to cancel", now + 7200)
    put("block." + ID % 5, limits.ask("Bash: npm publish --access public")); gmux("send", e, "--no-enter", "x")
    put("block." + ID % 6, r"\033]7501;state=working\007"); gmux("send", f, "--no-enter", "x")
    gmux("seen", d)
    wait(lambda: get(a)["asks"] and get(f)["state"] == "working" and get(e)["state"] == "approval", lambda: str([(x["name"], x["state"], x["asks"], x["message"]) for x in map(get, (a, e, f))]))
    with open(DIR + "/out", "w") as out, open(DIR + "/err", "w") as err:
        app = subprocess.Popen([APP + "/gmux-app"], stdout=out, stderr=err, env={**ENV, "GMUX_TEST": "overview", "GMUX_HOME": HOME, "XDG_CONFIG_HOME": HOME + "/.config"})
    end, seen = time.time() + 100, set()
    while time.time() < end and app.poll() is None and "\noverview: " not in open(DIR + "/out").read():
        for l in open(DIR + "/out"):
            w = l.split()
            if l.endswith("\n") and len(w) == 3 and w[0] == "shot" and w[1] not in seen:
                seen.add(w[1])
                if shots: subprocess.run(["screencapture", "-x", "-o", "-l" + w[2], f"{shots}/{w[1]}.png"])
        time.sleep(0.05)
    text = open(DIR + "/out").read(); last = text.strip().split("\n")[-1]
    print(text if "-v" in sys.argv else "\n".join(l for l in text.split("\n") if l.startswith("BAD")))
    print(last if last.startswith("overview:") else "overview: did not finish\n" + text[-600:] + open(DIR + "/err").read()[-600:])
    ok = last.startswith("overview: all")
finally:
    if app: app.kill(); app.wait()
    subprocess.run([reply.BIN, "kill", "--all"], env=ENV, capture_output=True); time.sleep(0.7)
    subprocess.run([reply.BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
sys.exit(not ok)
