#!/usr/bin/env python3
"""Who gets the keys: real ones, pressed over the whole Mac, so only on one that
nobody works on, and that has no gmux in use: tests/focus.py gmux.app
A card comes while someone writes in the quick terminal."""
import json, os, shutil, signal, subprocess, sys, time
import e2e
APP = os.path.abspath(sys.argv[1]); e2e.BIN = APP + "/Contents/MacOS/gmux"
import reply
from reply import DIR, ENV, HOME, ID, gmux, put, read, start, wait
if os.path.exists(os.path.expanduser("~/.gmux/gmux.sock")): sys.exit("a gmux is in use here")
KEYS = DIR + "/keys"
subprocess.run(["swiftc", "-suppress-warnings", os.path.dirname(os.path.abspath(__file__)) + "/bench/keys.swift", "-o", KEYS], check=True)
bad = 0


def keys(*a): subprocess.run([KEYS, *a], check=True); time.sleep(.5)
def app(): return json.loads(gmux("app"))
def screen(): return gmux("screen", str(app().get("quick") or quick))
def log(): return read("log." + ID % 1).lstrip("x")
def check(what, ok):
    global bad; bad += not ok
    print("ok  " if ok else "BAD ", what, "" if ok else f"| card {'card' in app()} quick {app().get('quick')} small {app().get('small_window')} log {log()!r} screen {screen().strip()[-60:]!r}", flush=True)
def asks(text):
    if "card" in app(): keys("ctrl+opt+a", "esc")
    if os.path.exists(f"{HOME}/log." + ID % 1): os.remove(f"{HOME}/log." + ID % 1)
    put("more." + ID % 1, text); gmux("send", "one", "--no-enter", "x")
    wait(lambda: "card" in app(), "no card came"); time.sleep(.9)
def writes(t):
    keys("=" + t); time.sleep(.3)
    return t in screen()


pid = None
try:
    reply.home(); start("one", "It is all done.", 1); gmux("new", "-n", "notes", "-C", "/tmp", "--", "/bin/cat")
    was = set(subprocess.run(["pgrep", "-x", "gmux-app"], capture_output=True, text=True).stdout.split())
    subprocess.run(["open", "-n", "-a", APP, "--env", "GMUX_SOCKET=" + ENV["GMUX_SOCKET"]], check=True)
    wait(lambda: os.path.exists(DIR + "/s.app.sock"), "the app does not start"); time.sleep(2)
    pid = int((set(subprocess.run(["pgrep", "-x", "gmux-app"], capture_output=True, text=True).stdout.split()) - was).pop())
    gmux("app", "select", "notes"); gmux("seen", "one")
    subprocess.run(["open", "-a", "Finder"]); time.sleep(1)
    keys("ctrl+opt+t"); wait(lambda: app().get("quick"), "no quick terminal"); time.sleep(1.5); quick = app()["quick"]
    n = len(json.loads(gmux("ls", "--json")))
    check("writing in the quick terminal", writes("echo aa"))
    asks("This part is ready. Shall I push it now?")
    check("a card came, and writing goes on", writes("bb") and "bb" not in log())
    keys("cmd+y"); time.sleep(1)
    check("⌘Y answers", "Yes, go ahead" in log() and "card" not in app())
    check("and writing goes on", writes("cc") and app().get("quick") == quick)
    asks("Another part is ready. Shall I push it now?")
    keys("ctrl+opt+a", "=not now", "return"); time.sleep(1)
    check("⌃⌥A, words, ⏎", "not now" in log() and "not now" not in screen())
    check("the keyboard is back in the quick terminal", writes("dd") and app().get("quick") == quick)
    asks("A third part is ready. Shall I push it now?")
    keys("cmd+w"); time.sleep(.5)
    check("⌘W puts the card away and ends nothing", "card" not in app() and len(json.loads(gmux("ls", "--json"))) == n and app().get("quick") == quick)
    check("and writing goes on again", writes("ee"))
    asks("A fourth part is ready. Shall I push it now?")
    keys("cmd+t"); time.sleep(1)
    check("⌘T opens its terminal, over the quick one", app().get("small_window") and app().get("quick") == quick and len(json.loads(gmux("ls", "--json"))) == n)
    keys("cmd+w"); time.sleep(.7)
    check("closed, the keyboard is back again", not app().get("small_window") and writes("ff"))
    asks("A fifth part is ready. Shall I push it now?")
    keys("ctrl+opt+a", "esc"); time.sleep(.5)
    check("⌃⌥A and esc, and back", "card" not in app() and writes("gg"))
    asks("The last part is ready. Shall I push it now?")
    keys("cmd+return"); time.sleep(1.2)
    check("⌘⏎ goes there, and the quick terminal leaves", app().get("session") == json.loads(gmux("get", "one"))["id"] and not app().get("quick") and "card" not in app())
except AssertionError as e:
    bad += 1; print("BAD ", e)
finally:
    if pid: os.kill(pid, signal.SIGKILL)
    subprocess.run([reply.BIN, "kill", "--all"], env=ENV, capture_output=True); time.sleep(.7)
    subprocess.run([reply.BIN, "stop"], env=ENV, capture_output=True); shutil.rmtree(DIR, ignore_errors=True)
print(f"focus: {bad} wrong" if bad else "focus: all right")
sys.exit(bool(bad))
