#!/usr/bin/env python3
"""Programs outlive the service: when it crashes, when another version takes
over, and when the keeper itself is gone.
usage: tests/keep.py [names]   (all by default, each on a service of its own)"""
import json, os, re, shutil, signal, socket, struct, subprocess, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e
from e2e import BIN, DIR, ENV, Window, gmux, wait

SOCK = ENV["GMUX_SOCKET"]
TICK = 'i=0; while :; do i=$((i+1)); echo "tick $i"; sleep 0.05; done'


def pid(sock=SOCK):
    out = subprocess.run(["lsof", "-t", sock], capture_output=True, text=True).stdout.split()
    return int(out[0]) if out else 0
def keeper(): return pid(DIR + "/s.keep.sock")
def ls(): return {i["name"]: i for i in json.loads(gmux("ls", "--json"))}
def new(n, *a): return gmux("new", "-n", n, "-C", DIR, "--", "/bin/bash", "--norc", *a)
def alive(p):
    try: os.kill(p, 0)
    except ProcessLookupError: return False
    return True
def ticks(b): return [int(x) for x in re.findall(rb"tick (\d+)\r?\n", b)]
def in_a_row(t): return t == list(range(t[0], t[0] + len(t)))
def kill(p, sig=signal.SIGKILL):
    os.kill(p, sig)
    wait(lambda: not alive(p), f"{p} does not end")
def back(old):
    wait(lambda: pid() not in (0, old), "no service came back")


ASKS = r"printf '\033[?2004h\033]7501;state=blocked:kind=permission:msg=QXBwbHk/\007'; read x; echo got $x; sleep 99"


def drain(w):
    try:
        while os.read(w.fd, 65536): pass
    except OSError: pass


def crash():
    new("tick", "-c", TICK); new("asks", "-c", ASKS); new("seven", "-c", "read x; exit 7"); new("short", "-c", "sleep 1.2; exit 0"); new("sh", "-i")
    gmux("send", "sh", "A=kept; cd /usr/bin")
    w, v = Window([BIN, "attach", "tick"]), Window([BIN, "attach", "seven"])
    w.until(b"tick 20\r\n")
    wait(lambda: ls()["asks"]["state"] == "approval" and ls()["sh"]["cwd"] == "/usr/bin", ls)
    time.sleep(0.5)
    before, old = ls(), pid()
    t = time.time()
    kill(old)
    back(old)
    after = ls()
    took = time.time() - t
    for n in ("tick", "asks", "seven", "sh"):
        assert after[n]["pid"] == before[n]["pid"] and alive(after[n]["pid"]), (n, before[n], after[n])
    assert after["asks"]["state"] == "approval" and after["asks"]["message"] == "Apply?", after["asks"]
    r = subprocess.run([BIN, "send", "asks", "yes"], env=ENV, capture_output=True, text=True)
    assert r.returncode == 1 and "Apply?" in r.stderr, r
    n = ticks(w.seen)[-1]
    w.until(f"tick {n + 40}\r\n".encode())
    assert b"\x1bc" not in w.seen and set(range(1, 21)) <= set(ticks(w.seen)), "the window lost what it showed"
    missed = set(range(1, n + 40)) - set(ticks(w.seen))
    os.write(v.fd, b"x\n")
    assert os.waitstatus_to_exitcode(os.waitpid(v.pid, 0)[1]) == 7
    wait(lambda: "short" not in ls(), "one that ended meanwhile is still there")
    gmux("send", "sh", "echo $A-$PWD")
    wait(lambda: "kept-/usr/bin" in gmux("text", "sh"), lambda: gmux("text", "sh"))
    gmux("send", "asks", "--force", "line one\nline two")
    wait(lambda: "[200~line one" in gmux("text", "asks"), lambda: "no longer known that pastes are marked: " + gmux("text", "asks"))
    w.close()
    print(f"ok  after a crash everything goes on, {took:.1f} s later; {len(missed)} lines not seen")


def again_and_again():
    new("tick", "-c", TICK)
    p = ls()["tick"]["pid"]
    for _ in range(4):
        old = pid()
        kill(old)
        wait(lambda: pid() not in (0, old), "no service came back", 40)
        wait(lambda: ls()["tick"]["pid"] == p, ls)
    print("ok  also when it crashes again and again")


def update():
    n = 400000
    new("many", "-c", f"read go; seq -f 'tick %.0f' 1 {n}; read x; echo said $x; sleep 99"); new("asks", "-c", ASKS); new("sh", "-i")
    new("full", "-c", r"seq 1 3000; printf '\033[?1049h\033[5;5Hfull \033[31mscreen'; read x; printf '\033[?1049l'; echo below; sleep 99")
    gmux("send", "sh", "seq 1 9000; A=kept")
    # The line it was asked with has that number too; and after the last one comes its prompt.
    wait(lambda: gmux("text", "sh").partition("\n9000\n")[2].strip() and "screen" in gmux("text", "full") and ls()["asks"]["state"] == "approval", ls)
    w = Window([BIN, "attach", "many"])
    gmux("send", "many", "go")
    w.until(b"tick 100\r\n")
    texts = {k: gmux("text", k) for k in ("sh", "asks", "full")}
    before, times = ls(), []
    # As quick as a real window; the last piece is enough.
    def read():
        try:
            while True:
                w.seen = w.seen[-200:] + os.read(w.fd, 65536)
                if b"said typed" in w.seen: said.set()
        except OSError: pass
    said = threading.Event()
    reads = threading.Thread(target=read, daemon=True)
    reads.start()
    for i in range(3):
        old, t = pid(), time.time()
        gmux("restart")
        times.append(time.time() - t)
        assert pid() not in (0, old) and not alive(old)
        if i == 0: os.write(w.fd, b"typed\n")
    after = ls()
    assert {k: v["pid"] for k, v in after.items()} == {k: v["pid"] for k, v in before.items()}, (before, after)
    assert after["asks"]["state"] == "approval" and after["asks"]["since"] == before["asks"]["since"]
    for k, t in texts.items(): assert gmux("text", k) == t, (k, t[-200:], gmux("text", k)[-200:])
    wait(lambda: "said typed" in gmux("text", "many"), lambda: "typed text lost: " + gmux("text", "many")[-200:])
    assert said.wait(20)
    t = ticks(gmux("text", "many").encode() + b"\n")
    assert t[-1] == n and in_a_row(t) and len(t) >= 40000, (len(t), t[:3], t[-3:])
    gmux("send", "full", "x")
    wait(lambda: "below" in gmux("text", "full") and "2999\n3000" in gmux("text", "full"), "what was under the full screen is gone")
    w.close()
    print(f"ok  another service takes over in {max(times):.2f} s, not a line lost of {n}, nor what was typed")


# Fills the screen, again whenever it hears that its size changed.
FULL = r"""
import os, signal, sys, time
had = None
def draw():
    global had
    # As Claude does it: a moment later, and only if the size is another one.
    time.sleep(0.03)
    c, r = now = os.get_terminal_size()
    if now == had: return
    had = now
    sys.stdout.write("\033[H\033[2J" + "".join(f"\033[{y + 1};1H" + (f"{y:03}" + "=" * 500)[:c - 1] + "|" for y in range(r))); sys.stdout.flush()
signal.signal(signal.SIGWINCH, lambda *_: None)
signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGWINCH])
sys.stdout.write("\033[?1049h"); draw()
while True: signal.sigwait([signal.SIGWINCH]); draw()
"""


def resized():
    """The window gets another size just while the service changes: its picture
    was handed over small, its program drew for the big one, once and too early."""
    # What takes a while to hand over.
    for i in range(4): new(f"long{i}", "-c", "seq -f 'a line that is there to be long %.0f' 1 50000; sleep 99")
    gmux("new", "-n", "full", "--size", "120x41", "--", sys.executable, "-c", FULL)
    wait(lambda: all("long 50000" in gmux("text", f"long{i}") for i in range(4)), "no history")
    def whole():
        l = gmux("screen", "full").splitlines()
        return len(l) == 41 and all(x.startswith(f"{y:03}=") and len(x) == 120 and x.endswith("|") for y, x in enumerate(l))
    wait(whole, "never drawn")
    for i in range(24):
        w = Window([BIN, "attach", "full"], cols=97, rows=34)
        threading.Thread(target=drain, args=(w,), daemon=True).start()
        time.sleep(0.15)
        r = subprocess.Popen([BIN, "restart"], env=ENV, stdout=subprocess.DEVNULL)
        time.sleep(0.004 * i); w.size(120, 41)
        assert r.wait(30) == 0
        wait(whole, lambda: f"cut, {4 * i} ms after the start:\n" + gmux("screen", "full"), 4)
        w.close()
    # Each takeover starts a spare service, which waits this long for its turn.
    time.sleep(0.7)
    print("ok  a window resized while another service takes over is not cut")


def there_and_back():
    """Two sizes so close together that the program only sees the one it had."""
    gmux("new", "-n", "full", "--size", "120x41", "--", sys.executable, "-c", FULL)
    def whole(): l = gmux("screen", "full").splitlines(); return len(l) == 41 and all(x.startswith(f"{y:03}=") and len(x) == 120 and x.endswith("|") for y, x in enumerate(l))
    wait(whole, "never drawn")
    def frame(kind, x): b = json.dumps(x).encode(); return bytes([kind]) + struct.pack("<I", len(b)) + b
    def size(c, r): return {"cols": c, "rows": r, "width": c * 8, "height": r * 16}
    for i in range(5):
        s = socket.socket(socket.AF_UNIX); s.connect(SOCK)
        s.sendall(frame(1, {"do": "attach", "session": "full", "size": size(97, 34)}) + frame(3, size(120, 41)))
        threading.Thread(target=lambda: [None for _ in iter(lambda: s.recv(65536), b"")], daemon=True).start()
        wait(lambda: ls()["full"]["attached"], "no window")
        time.sleep(0.15)
        wait(whole, lambda: "cut, and not drawn again:\n" + gmux("screen", "full"), 4)
        s.shutdown(socket.SHUT_RDWR); time.sleep(0.1)
    print("ok  a program that did not notice a change of size draws itself again")


def just_quiet():
    """The small copy of the screen, made when output pauses, never replaces the whole history."""
    for i in range(12): new(f"q{i}", "-c", "while read x; do seq 1 3000; echo end $x; done")
    for n in range(12):
        for i in range(12): gmux("send", f"q{i}", f"round{n}")
        # A quarter of a second after the last output, more or less.
        time.sleep(0.02 * n)
        gmux("restart")
        time.sleep(0.4)
        for i in range(12):
            t = gmux("text", f"q{i}")
            assert t.count("\n3000\n") == n + 1 and f"end round{n}" in t, (n, i, len(t.splitlines()))
    print("ok  whatever the moment, the history is handed over")


def without_keeper():
    new("tick", "-c", TICK); new("seven", "-c", "read x; exit 7")
    p, k, old = ls()["tick"]["pid"], keeper(), pid()
    kill(k)
    wait(lambda: keeper() not in (0, k), "no new keeper")
    assert pid() == old and ls()["tick"]["pid"] == p
    time.sleep(0.5)
    kill(old)
    back(old)
    wait(lambda: ls()["tick"]["pid"] == p, ls)
    k = keeper()
    os.kill(k, signal.SIGTERM)                  # politely
    wait(lambda: keeper() not in (0, k) and not alive(k), "no new keeper")
    gmux("send", "seven", "x")
    wait(lambda: "seven" not in ls(), "end not noticed")
    assert ls()["tick"]["pid"] == p
    print("ok  without its keeper too: another one takes over")


def hangs():
    new("tick", "-c", TICK)
    k = keeper()
    os.kill(k, signal.SIGSTOP)
    try:
        t = time.time()
        for i in range(30): gmux("rename", "1", f"n{i}")
        assert "tick" in gmux("text", "1") and time.time() - t < 3, "a keeper that hangs holds up the service"
    finally: os.kill(k, signal.SIGCONT)
    gmux("rename", "1", "tick")
    old, p = pid(), ls()["tick"]["pid"]
    os.kill(old, signal.SIGSTOP)
    t = time.time()
    gmux("restart")
    assert time.time() - t < 6 and not alive(old) and ls()["tick"]["pid"] == p
    print("ok  a service that hangs is replaced, programs go on")


def both():
    new("tick", "-c", TICK); new("sh", "-i")
    p, a, b = ls()["sh"]["pid"], pid(), keeper()
    for x in (b, a): os.kill(x, signal.SIGKILL)
    wait(lambda: not alive(a) and not alive(b), "")
    wait(lambda: ls()["sh"]["pid"] != p, ls)
    wait(lambda: not alive(p), "the old shell is still there")
    print("ok  with both gone, sessions open again as after a restart")


def stop():
    new("tick", "-c", TICK); new("deaf", "-c", "trap '' HUP; sleep 3"); new("sh", "-i")
    w = Window([BIN, "attach", "tick"])
    w.until(b"tick 3")
    p, a, b = [x["pid"] for x in ls().values()], pid(), keeper()
    gmux("stop")
    w.until(b"service stopped", 2)
    wait(lambda: not any(map(alive, [a, b, p[0], p[2]])), "something still runs")
    time.sleep(1)
    assert pid() == 0, "it came back by itself"
    assert "sh" in ls()
    print("ok  stopping ends the programs, and nothing starts by itself")


def shutdown():
    """Everything is asked to end at the same time, the programs first."""
    new("sh", "-i"); new("sleeps", "-c", "trap 'exit 143' TERM; while :; do sleep 0.1; done")
    p, a, b = ls()["sleeps"]["pid"], pid(), keeper()
    os.kill(p, signal.SIGTERM); os.kill(b, signal.SIGTERM); time.sleep(0.1); os.kill(a, signal.SIGTERM)
    wait(lambda: not alive(a) and not alive(b), "still there", 3)
    saved = [x["name"] for x in json.load(open(DIR + "/s.sessions.json"))]
    assert saved == ["sh", "sleeps"], saved
    print("ok  nothing is forgotten when the Mac shuts down")


def deaf():
    """A keeper that says nothing at all is replaced, as the service holds the terminals too."""
    new("tick", "-c", TICK)
    k, p, old = keeper(), ls()["tick"]["pid"], pid()
    os.kill(k, signal.SIGSTOP)
    r = subprocess.run([BIN, "new", "--", "/bin/sleep", "9"], env=ENV, capture_output=True, text=True)
    assert r.returncode == 1 and "keeper does not answer" in r.stderr, r
    assert ls()["tick"]["pid"] == p and pid() == old
    os.kill(k, signal.SIGCONT)
    print("ok  one that hangs is said to")


def folder():
    new("tick", "-c", TICK)
    p, old = ls()["tick"]["pid"], pid()
    # In one step: the service puts things back at once.
    os.rename(DIR, DIR + "-gone")
    shutil.rmtree(DIR + "-gone")
    wait(lambda: os.path.exists(DIR + "/s.keep.sock") and os.path.exists(SOCK), "no way in")
    old = pid()
    kill(old)
    back(old)
    assert ls()["tick"]["pid"] == p
    print("ok  also after its folder was deleted")


def empty():
    s = new("one", "-c", "read x")
    k, old = keeper(), pid()
    gmux("kill", s)
    wait(lambda: not ls(), ls)
    gmux("restart")
    assert pid() != old
    kill(pid())
    time.sleep(1)
    assert pid() == 0 and keeper() == 0, "something runs for nothing"
    new("two", "-c", TICK)
    print("ok  with nothing to keep, nothing stays")


def history():
    s = new("long", "-c", "seq 1 130000; sleep 99")
    wait(lambda: gmux("text", s).rstrip().endswith("130000"), "")
    n = len(gmux("text", s).splitlines())
    assert 48000 < n < 56000, n
    gmux("edit", json.dumps({"op": "history", "lines": 10000}))
    n = len(gmux("text", s).splitlines())
    assert 9000 < n < 16000, n
    gmux("restart")
    gmux("edit", json.dumps({"op": "history", "lines": 100000}))
    s = new("more", "-c", "seq 1 130000; sleep 99")
    wait(lambda: gmux("text", s).rstrip().endswith("130000"), "")
    n = len(gmux("text", s).splitlines())
    assert 98000 < n < 106000, n
    time.sleep(6)
    b = json.loads(gmux("status"))["bytes"]
    assert b < 40e6, b
    print(f"ok  keeps as many lines as set; {b / 1e6:.0f} MB with {n} of them, packed")


def stays_away():
    """Stopped right after a takeover, and opened again right after that."""
    for d in (0, 0.1, 0.3):
        new("a", "-c", TICK); gmux("restart"); time.sleep(d); gmux("stop"); time.sleep(1.2)
        assert not pid() and not keeper(), f"it came back, stopped {d} s after the takeover"
    new("b", "-c", TICK); gmux("restart"); gmux("stop"); new("c", "-c", TICK)
    assert "c" in ls(), ls()
    time.sleep(1); assert "c" in ls(), ls()
    print("ok  stopped right after an update it stays away, and opens when asked")


ALL = [stays_away, crash, again_and_again, update, resized, there_and_back, just_quiet, without_keeper, hangs, both, stop, shutdown, deaf, folder, empty, history]

if __name__ == "__main__":
    names = sys.argv[1:]
    if len(names) != 1:
        ps = [(f.__name__, subprocess.Popen([sys.executable, __file__, f.__name__], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)) for f in ALL if not names or f.__name__ in names]
        bad = 0
        for n, p in ps:
            out = p.communicate()[0]
            print(out if p.returncode == 0 else f"BAD {n}\n{out[-1800:]}", end="")
            bad |= p.returncode != 0
        os.rmdir(DIR)
        sys.exit(bad)
    try: globals()[names[0]]()
    finally:
        left = [p for p in (pid(), keeper()) if p]
        subprocess.run([BIN, "stop"], env=ENV)
        time.sleep(0.2)
        for p in left:
            if alive(p): os.kill(p, signal.SIGKILL)
        shutil.rmtree(DIR, ignore_errors=True)
