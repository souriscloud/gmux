#!/usr/bin/env python3
"""Runs the real service on a private socket: persistence, then measurements.
usage: tests/e2e.py [check|measure]   (both by default)"""
import fcntl, json, os, pty, select, signal, statistics, struct, subprocess, sys, tempfile, termios, time, tty

BIN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../target/release/gmux")
DIR = tempfile.mkdtemp(prefix="gmux-e2e-", dir="/tmp")
ENV = {**os.environ, "GMUX_SOCKET": DIR + "/s.sock", "TERM": "xterm-256color"}


def gmux(*a):
    r = subprocess.run([BIN, *a], env=ENV, capture_output=True, text=True, timeout=20)
    assert r.returncode == 0, (a, r.stderr)
    return r.stdout.strip("\n")


class Window:
    """A terminal window, as far as the program in it can tell."""
    def __init__(self, argv, cols=80, rows=24):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("4H", rows, cols, cols * 8, rows * 16))
            os.execvpe(argv[0], argv, ENV)
        self.seen = b""

    def until(self, what, secs=10):
        end = time.time() + secs
        while what not in self.seen:
            left = end - time.time()
            assert left > 0 and select.select([self.fd], [], [], left)[0], f"no {what!r} in {self.seen[-300:]!r}"
            self.seen += os.read(self.fd, 65536)

    def close(self, sig=signal.SIGKILL):
        os.kill(self.pid, sig)
        os.waitpid(self.pid, 0)
        os.close(self.fd)


def wait(f, what, secs=10):
    end = time.time() + secs
    while not f():
        assert time.time() < end, what
        time.sleep(0.02)


def service_pid():
    out = subprocess.run(["lsof", "-t", ENV["GMUX_SOCKET"]], capture_output=True, text=True).stdout.split()
    return int(out[0])


def check():
    s = gmux("new", "-n", "work", "-C", "/tmp", "/bin/sh", "-c",
             'printf "\\033]2;my title\\007"; i=0; while :; do i=$((i+1)); echo "tick $i"; sleep 0.1; done')
    w = Window([BIN, "attach", s])
    w.until(b"tick 5")
    w.close()                                   # force quit
    n = max(int(l[5:]) for l in gmux("text", s).splitlines() if l.startswith("tick "))
    time.sleep(1)
    w = Window([BIN, "attach", "work"])
    w.until(f"tick {n + 6}".encode())
    assert b"tick 1\r\n" in w.seen and b"my title" in w.seen, "scrollback or title lost"
    ticks = [int(l[5:]) for l in w.seen.decode().replace("\x1b[K", "").split("\r\n") if l.startswith("tick ") and l[5:].isdigit()]
    assert ticks == list(range(1, len(ticks) + 1)), f"lost or doubled output: {ticks}"
    print("ok  survives a killed window, nothing lost or doubled")

    info = json.loads(gmux("ls", "--json"))[0]
    assert info["title"] == "my title" and info["attached"] and info["cwd"] == "/private/tmp", info
    w2 = Window([BIN, "attach", s])
    w2.until(b"tick 1\r\n")
    w.until(b"opened in another window")
    os.waitpid(w.pid, 0)
    wait(lambda: json.loads(gmux("ls", "--json"))[0]["attached"], "second window lost the session")
    w2.until(f"tick {n + 20}".encode())
    print("ok  a second window takes over cleanly")
    gmux("kill", s)
    w2.until(b"")
    wait(lambda: gmux("ls") == "", "session still listed after kill")

    s = gmux("new", "/bin/sh", "-c", "trap 'stty size' WINCH; stty size; while :; do sleep 0.05; done")
    w = Window([BIN, "attach", s], cols=100, rows=30)
    w.until(b"30 100")
    fcntl.ioctl(w.fd, termios.TIOCSWINSZ, struct.pack("4H", 40, 120, 960, 640))
    os.kill(w.pid, signal.SIGWINCH)
    w.until(b"40 120")
    w.close()
    gmux("kill", s)
    print("ok  follows the window size")

    # Queries are answered with no window there, and paste cannot break out.
    s = gmux("new", "/bin/bash", "-c", r"""stty raw -echo; printf '\033[6n\033[?2004h'; IFS= read -rsn6 a; printf '%q ' "$a"; IFS= read -rsn30 b; printf '%q' "$b"; sleep 9""")
    wait(lambda: "1\\;1R" in gmux("text", s) or "[1;1R" in gmux("text", s), "cursor query not answered: " + gmux("text", s))
    gmux("send", s, "a\x1b[201~b" + "c" * 20)
    wait(lambda: "[200~a[201~bccc" in gmux("text", s), "paste: " + gmux("text", s))
    gmux("kill", s)
    print("ok  answers queries while detached, pastes safely")

    s = gmux("new", "/bin/sh", "-c", "sleep 0.5; exit 7")
    w = Window([BIN, "attach", s])
    assert os.waitstatus_to_exitcode(os.waitpid(w.pid, 0)[1]) == 7
    print("ok  passes on the exit code")

    # Spaces: variables, agents typed into a shell, splits, ending, coming back.
    def info(i):
        return next((x for x in json.loads(gmux("ls", "--json")) if x["id"] == int(i)), None)
    work = gmux("edit", json.dumps({"op": "add_space", "name": "Work"}))
    gmux("edit", json.dumps({"op": "env", "id": int(work), "key": "PROFILE", "value": "work one"}))
    sh = gmux("new", "--space", "work", "-C", "/tmp", "--", "/bin/bash", "--norc", "-i")
    wait(lambda: "$" in gmux("text", sh), "no prompt")
    assert info(sh)["running"] == "" and info(sh)["agent"] == "", info(sh)
    gmux("send", sh, 'echo "[$PROFILE]"; (exec -a /opt/x/claude sleep 60)')
    wait(lambda: "[work one]" in gmux("text", sh), "the space's variable is missing")
    wait(lambda: info(sh)["agent"] == "claude", f"agent not seen: {info(sh)}", 3)
    os.killpg(int(subprocess.run(["pgrep", "-f", "/opt/x/claude 60"], capture_output=True, text=True).stdout.split()[0]), signal.SIGINT)
    wait(lambda: info(sh)["agent"] == "" and info(sh)["running"] == "", "agent still shown after it ended", 3)
    print("ok  knows which agent runs, even one typed into a shell")

    side = gmux("new", "--split", sh, "--down", "-C", "/tmp", "--", "/bin/sh", "-c", "trap '' HUP TERM; echo up; while :; do sleep 1; done")
    assert f"{sh} tmp | {side} tmp" in gmux("spaces"), gmux("spaces")
    gmux("rename", side, "deaf")
    wait(lambda: "up" in gmux("text", "deaf"), "did not start")
    pid = info(side)["pid"]
    gmux("kill", "--all")
    wait(lambda: gmux("ls") == "", "sessions left after kill --all", 8)
    try:
        os.kill(pid, 0)
        raise AssertionError("the program is still running")
    except ProcessLookupError:
        pass
    print("ok  ends every session, also one that refuses")

    # A program that speaks OSC 7501, asked whether that is supported, window or not.
    ask = r'''stty raw -echo; printf '\033]7501;?\033\\'; IFS= read -rsn8 a; stty sane; printf '%q\n' "$a";
              printf '\033]7501;state=blocked:kind=permission:msg=QXBwbHk/\007'; read x; printf '\033]7501;state=done\007'; read y; exit 3'''
    s = gmux("new", "--", "/bin/bash", "-c", ask)
    w = Window([BIN, "attach", s])
    wait(lambda: info(s)["state"] == "approval" and info(s)["message"] == "Apply?" and info(s)["attention"], f"{info(s)}", 4)
    r = subprocess.run([BIN, "send", s, "yes"], env=ENV, capture_output=True, text=True)
    assert r.returncode == 1 and "Apply?" in r.stderr, "typed into an approval"
    gmux("send", s, "--force", "yes")
    wait(lambda: info(s)["state"] == "done", "not done")
    gmux("seen", s)
    wait(lambda: info(s)["state"] == "idle", "still done after it was seen")
    w.close()
    gmux("kill", s)
    print("ok  tells approval from done, never types into an approval")

    s = gmux("new", "--", "/bin/bash", "-c", "sleep 60")
    line = json.dumps({"context_window": {"used_percentage": 37}, "rate_limits": {"five_hour": {"used_percentage": 64, "resets_at": 5}}, "workspace": {"project_dir": DIR}})
    os.makedirs(DIR + "/.claude", exist_ok=True)
    open(DIR + "/.claude/settings.json", "w").write(json.dumps({"statusLine": {"type": "command", "command": "echo mine; cat | wc -c"}}))
    r = subprocess.run([BIN, "meter"], input=line, env={**ENV, "GMUX_SESSION": s}, capture_output=True, text=True)
    assert r.stdout.split() == ["mine", str(len(line))], r
    assert info(s)["context"] == 37, info(s)
    gmux("kill", s)
    print("ok  measures Claude and still shows its own status line")

    before = gmux("spaces")
    gmux("stop")
    assert gmux("spaces") == before and "Work" in before, "spaces lost with the service"
    mode = os.stat(DIR + "/s.layout.json").st_mode & 0o777
    assert mode == 0o600, oct(mode)
    print("ok  spaces are there again after a restart")


ECHO = [sys.executable, "-c", "import os,tty; tty.setraw(0); os.write(1,b'ready')\nwhile True: os.write(1, os.read(0, 4096))"]


def latency(argv, n=1500):
    w = Window(argv)
    w.until(b"ready")
    time.sleep(0.2)
    t = []
    for i in range(n):
        a = time.perf_counter()
        os.write(w.fd, b"x")
        os.read(w.fd, 100)
        t.append((time.perf_counter() - a) * 1e6)
        time.sleep(0.001)
    w.close()
    t.sort()
    return statistics.median(t), t[int(n * 0.99)]


def throughput(argv, before=lambda: None):
    w = Window(argv)
    before()
    t = time.time()
    n = 0
    tail = b""
    while b"ALLDONE" not in tail:
        d = os.read(w.fd, 65536)
        n += len(d)
        tail = (tail + d)[-100:]
    dt = time.time() - t
    w.close()
    return n / dt / 1e6


def measure():
    direct = latency(ECHO)
    s = gmux("new", *ECHO)
    via = latency([BIN, "attach", s])
    print(f"key → echo     direct {direct[0]:.0f} µs (p99 {direct[1]:.0f})   through gmux {via[0]:.0f} µs (p99 {via[1]:.0f})")
    gmux("kill", s)

    f = DIR + "/big"
    with open(f, "w") as o:
        for i in range(600000):
            o.write(f"\x1b[3{i % 8}m{i} the quick brown fox jumps over the lazy dog, again\x1b[0m\n")
    d = throughput(["/bin/sh", "-c", f"cat {f}; echo ALLDONE"])
    s = gmux("new", "/bin/sh", "-c", f"read x; cat {f}; echo ALL''DONE")
    v = throughput([BIN, "attach", s], lambda: (time.sleep(0.3), gmux("send", s, "go")))
    print(f"output         direct {d:.0f} MB/s   through gmux {v:.0f} MB/s")

    pid = service_pid()
    ids = [gmux("new", "/bin/sh", "-c", f"head -20000 {f}; read x") for _ in range(15)]
    time.sleep(3)
    def cpu():
        out = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        m, sec = out.split(":")
        return int(m) * 60 + float(sec)
    fp = subprocess.run(["footprint", str(pid)], capture_output=True, text=True).stdout
    fp = next((l.strip() for l in fp.splitlines() if "Footprint:" in l), "?")
    a = cpu()
    time.sleep(15)
    print(f"15 sessions with full scrollback: {fp}")
    print(f"idle CPU       {(cpu() - a) / 15 * 100:.2f} % over 15 s")
    t = time.time()
    w = Window([BIN, "attach", ids[7]])
    w.until(b"19999 the quick")
    print(f"reopen a session with full scrollback: {(time.time() - t) * 1000:.0f} ms")
    w.close()
    for i in ids:
        gmux("kill", i)


if __name__ == "__main__":
    what = sys.argv[1:] or ["check", "measure"]
    try:
        gmux("ls")
        for w in what:
            {"check": check, "measure": measure}[w]()
    finally:
        try:
            os.kill(service_pid(), signal.SIGTERM)
        except (IndexError, ProcessLookupError):
            pass
        subprocess.run(["rm", "-rf", DIR])
