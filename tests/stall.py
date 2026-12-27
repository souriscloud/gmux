#!/usr/bin/env python3
"""One thing misbehaves, and the others must not notice; and very many at once."""
import os, resource, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import soak

MOST = 250      # ms; normal is 1, more only because the tests run side by side


def others(s, secs=9):
    l, worst, end = soak.Link(s.path), 0, time.time() + secs
    while time.time() < end:
        t = time.time()
        l.ask("list"); l.ask("rename", session="calm", name="calm"); l.ask("send", session="calm", text="x", enter=False)
        worst = max(worst, time.time() - t)
        time.sleep(0.01)
    return worst * 1000

def frozen_list(s):
    ls = [soak.Link(s.path) for _ in range(3)]
    for l in ls: l.put(1, b'{"do":"watch"}')
    s.new("r", "/bin/bash", "-c", "i=0; while :; do printf '\\033]2;t%d\\007' $((i++)); sleep .002; done")
    return ls

def frozen_window(s):
    return s.attach(s.new("loud", "/bin/sh", "-c", "exec yes 012345678901234567890123456789"))

def asks(s):
    s.new("asks", "/bin/bash", "-c", "stty raw -echo; while :; do printf '\\033[c\\033[6n\\033[5n'; done")

def half(s):
    l = soak.Link(s.path)
    l.s.sendall(b"\x01\xff\x00\x00\x00{")
    return l

def deaf(s):
    l = s.attach(s.new("deaf", "/bin/sh", "-c", "stty raw; exec sleep 99"))
    l.s.settimeout(1)
    try: l.put(2, b"y" * 200000)
    except OSError: pass
    return l

CASES = {"nothing wrong": lambda s: None, "windows that stopped reading the list": frozen_list, "a window that stopped reading its terminal": frozen_window,
         "a program that asks and never listens": asks, "half a request": half, "a paste into a program that never reads": deaf}

def case(name, f):
    s = soak.Soak(name)
    try:
        s.new("calm", "/bin/cat")
        hold = f(s)
        time.sleep(0.3)
        ms = others(s)
        print(f"{'ok  ' if ms < MOST else 'BAD '} {name}: {ms:.1f} ms at worst", flush=True)
        return ms < MOST
    except Exception as e:
        print(f"BAD  {name}: {type(e).__name__} {e}", flush=True)
        return False
    finally:
        s.quit()

def many():
    """200 sessions and 60 windows, started where macOS allows 256 files."""
    resource.setrlimit(resource.RLIMIT_NOFILE, (256, resource.getrlimit(resource.RLIMIT_NOFILE)[1]))
    s = soak.Soak("many")
    try:
        for i in range(200): s.new(f"m{i}", "/bin/sh", "-c", "ulimit -n; exec sleep 500")
        hold = [s.attach(str(i)) for i in range(1, 61)]
        for l in hold: l.frame()
        time.sleep(1)
        inside, was = s.link.ask("text", session="1")["text"].strip(), s.look()
        assert inside == "256", inside
        s.link.ask("kill", sessions=[str(x["id"]) for x in s.link.ask("list")["sessions"]])
        for l in hold: l.s.close()
        time.sleep(5)
        now = s.look()
        # Files of both processes.
        assert now[1] < 32 and now[2] < 10 and now[3] == 0, now
        print(f"ok   200 sessions, 60 windows: {was[0]} MB, {was[1]} files; afterwards {now[0]} MB, {now[1]} files, {now[2]} threads", flush=True)
        return True
    except Exception as e:
        print(f"BAD  many: {type(e).__name__} {e}", flush=True)
        return False
    finally:
        s.quit()

if __name__ == "__main__":
    kids = []
    for f in [lambda n=n, c=c: case(n, c) for n, c in CASES.items()] + [many]:
        p = os.fork()
        if p == 0: os._exit(0 if f() else 1)
        kids.append(p)
    sys.exit(max(os.waitstatus_to_exitcode(os.waitpid(p, 0)[1]) for p in kids))
