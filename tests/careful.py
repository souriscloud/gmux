#!/usr/bin/env python3
"""What once went wrong and must not again: nothing typed gets lost or ends up
in the wrong place, no session is forgotten, no output ends the service.
usage: tests/careful.py [names]   (all by default, each on a service of its own)"""
import json, os, re, signal, subprocess, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e2e, soak
from e2e import BIN, DIR, ENV, Window, gmux, service_pid, wait

HOME = DIR + "/fresh"
# Draws its field again with every key, and asks for something while it works.
DRAWS = r"""#!/bin/bash
[ -n "$GMUX_FAKE" ] || GMUX_FAKE=1 exec -a claude /bin/bash "$0" "$@"
v=$(basename "$(readlink ~/.local/bin/claude)")
while [ $# -gt 0 ]; do [ "$1" = --resume ] && id=$2; shift; done
id=${id:-3dc2498f-64f6-40b3-8aad-$(printf %012d $$)}
d=~/.claude/projects/$(pwd | sed 's/[^a-zA-Z0-9]/-/g'); mkdir -p ~/.claude/sessions "$d"
echo "{\"sessionId\":\"$id\",\"version\":\"$v\",\"status\":\"idle\",\"startedAt\":$(date +%s)000}" > ~/.claude/sessions/$$.json
[ -s "$d/$id.jsonl" ] || echo '{"type":"permission-mode","permissionMode":"plan"}' > "$d/$id.jsonl"
trap 'rm ~/.claude/sessions/$$.json; exit 143' TERM
stty -echo -icanon min 1; buf=
printf '\033]7501;state=done\007'
draw() { printf '\033[H\033[Jv%s\n---\n\xe2\x9d\xaf %s' "$v" "$buf"; }
draw
while :; do
  if IFS= read -rsn1 -d '' -t 1 c; then
    case "$c" in $'\r'|$'\n') buf=; printf '\033]7501;state=working\007'; n=0;; *) buf="$buf$c";; esac
    draw
  else
    [ -n "$n" ] && n=$((n+1))
    [ "$n" = 1 ] && printf '\033]7501;state=blocked:kind=permission\007'
    [ "$n" = 2 ] && printf '\033]7501;state=working\007'
    [ "$n" = 3 ] && { printf '\033]7501;state=done\007'; n=; }
  fi
done
"""


def install(v, text=e2e.CLAUDE):
    f = f"{HOME}/v/{v}"
    open(f, "w").write(text)
    os.chmod(f, 0o755)
    os.utime(f, (time.time() - 99,) * 2)
    os.symlink(f, HOME + "/new")
    os.rename(HOME + "/new", HOME + "/.local/bin/claude")


def ls(): return {i["name"]: i for i in json.loads(gmux("ls", "--json"))}
def new(n, *a): return gmux("new", "-n", n, "-C", DIR + "/p.q", *a)
def bash(n): new(n, "--", "/bin/bash", "--norc", "-i")
def up(n, v): wait(lambda: "v" + v in gmux("text", n) and ls()[n]["agent"] == "claude" and ls()[n]["resumes"], lambda: (ls()[n], gmux("text", n)))
def renew(): return subprocess.Popen([BIN, "refresh"], env=ENV, stdout=subprocess.PIPE, text=True)
def alive(pid):
    try: os.kill(pid, 0)
    except ProcessLookupError: return False
    return True


def stop(sig=signal.SIGTERM):
    pid = service_pid()
    os.kill(pid, sig)
    wait(lambda: not alive(pid), "does not end")


def crash():
    """Wide characters inside a link on a very large screen."""
    new("other", "--", "/bin/sh", "-c", "exec sleep 500")
    a, pid = ls()["other"]["pid"], service_pid()
    open(DIR + "/out", "wb").write(b"\x1b[?1049h\x1b]8;;http://x\x1b\\" + "\u65e5".encode() * 60000)
    new("bad", "--size", "400x120", "--", "/bin/sh", "-c", f"cat {DIR}/out; echo; echo DONE; sleep 99")
    wait(lambda: "DONE" in gmux("text", "bad"), "output did not arrive")
    # Made small while a link is open, and large again.
    new("grows", "--", "/bin/sh", "-c", f"read x; cat {DIR}/out; sleep 99")
    w = Window([BIN, "attach", "grows"])
    import fcntl, struct, termios
    os.write(w.fd, b"\r")
    time.sleep(0.3)
    fcntl.ioctl(w.fd, termios.TIOCSWINSZ, struct.pack("4H", 120, 400, 3200, 1920))
    time.sleep(0.5)
    gmux("send", "grows", "\u65e5" * 9000)
    time.sleep(0.5)
    assert alive(pid) and alive(a) and service_pid() == pid
    w.close()


def killed_at_start():
    for i in range(12): new(f"s{i}", "--agent", "shell")
    file = DIR + "/s.sessions.json"
    wait(lambda: len(json.load(open(file))) == 12, "not saved")
    stop()
    for ms in (10, 40, 90, 160):
        p = subprocess.Popen([BIN, "serve"], env=ENV, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(ms / 1000)
        p.kill()
        p.wait()
        assert len(json.load(open(file))) == 12, f"forgotten after {ms} ms"
    names = sorted(x["name"] for x in json.loads(gmux("ls", "--json")))
    assert names == sorted(f"s{i}" for i in range(12)), names


def not_there():
    """An agent that cannot start for once keeps its place and conversation."""
    install("2.0.9")
    new("work", "--agent", "claude")
    up("work", "2.0.9")
    time.sleep(0.6)
    stop()
    os.rename(HOME + "/.local/bin/claude", HOME + "/gone")
    wait(lambda: "not installed" in ls()["work"]["message"], ls)
    stop()
    os.rename(HOME + "/gone", HOME + "/.local/bin/claude")
    wait(lambda: "--resume" in gmux("text", "work"), lambda: gmux("text", "work"))


def broken():
    """What was written meanwhile is not for the shell."""
    install("2.0.9")
    bash("typed")
    gmux("send", "typed", "claude")
    up("typed", "2.0.9")
    w = Window([BIN, "attach", "typed"])
    w.until("❯".encode())
    install("2.0.11", "#!/bin/bash\necho broken; exit 3\n")
    time.sleep(3.2)
    p = renew()
    time.sleep(1)
    os.write(w.fd, f"touch {DIR}/run\r".encode())
    said = p.communicate()[0]
    time.sleep(0.5)
    assert "did not come back" in said and f"touch {DIR}/run" in said and not os.path.exists(DIR + "/run"), said
    w.close()


def draft():
    install("2.0.9", DRAWS)
    w = {}
    for n in ("asked", "plain"):
        new(n, "--agent", "claude")
        up(n, "2.0.9")
        w[n] = Window([BIN, "attach", n])
        w[n].until("❯".encode())
    os.write(w["asked"].fd, b"go\r")
    time.sleep(0.4)
    for n in w: os.write(w[n].fd, b"my long draft")
    time.sleep(6)
    assert ls()["asked"]["state"] == "done", ls()
    install("2.0.10", DRAWS)
    said = gmux("refresh")
    assert said.count("not sent") == 2 and all("❯ my long draft" in gmux("text", n) for n in w), said
    for x in w.values(): x.close()


def send():
    """Told to a session just while its Claude is replaced."""
    for i, off in enumerate((0.05, 0.3, 0.8)):
        n = f"t{i}"
        install("2.0.9")
        bash(n)
        gmux("send", n, "claude")
        up(n, "2.0.9")
        install("2.0.10")
        time.sleep(3.2)
        p = renew()
        time.sleep(off)
        gmux("send", n, f"touch {DIR}/{n}")
        p.communicate()
        wait(lambda: f"got touch {DIR}/{n}" in gmux("text", n), lambda: gmux("text", n))
        assert not os.path.exists(f"{DIR}/{n}")
        gmux("kill", n)


def paste():
    """A long paste into a program that answers with more than it gets."""
    for amp, size in ((25, 100_000), (8, 400_000), (1, 4_000_000)):
        s = gmux("new", sys.executable, "-c", f"import os,tty\ntty.setraw(0); os.write(1,b'ready'); n=0\nwhile n<{size}:\n b=os.read(0,1024); n+=len(b); b=b*{amp}\n while b: b=b[os.write(1,b):]\nos.write(1,b'ALLDONE'); import time; time.sleep(99)")
        w = Window([BIN, "attach", s])
        w.until(b"ready")
        def write():
            b = b"x" * size
            while b: b = b[os.write(w.fd, b):]
        threading.Thread(target=write, daemon=True).start()
        w.until(b"ALLDONE", 20)
        w.close()


def files():
    """Programs started at the same moment get nothing of each other."""
    gmux("ls")
    def go():
        l = soak.Link(ENV["GMUX_SOCKET"])
        for i in range(12): l.ask("new", name="f", command=["/bin/sleep", "60"], cwd="/tmp", env={}, size=soak.SIZE)
    all = [threading.Thread(target=go) for _ in range(12)]
    for t in all: t.start()
    for t in all: t.join()
    kids = subprocess.run(["pgrep", "-P", str(service_pid(DIR + "/s.keep.sock")), "sleep"], capture_output=True, text=True).stdout.split()
    out = subprocess.run(["lsof", "-n", "-P", "-p", ",".join(kids)], capture_output=True, text=True).stdout.splitlines()
    extra = [x for x in out if re.search(r"\s([3-9]|\d\d+)[urw]?\s+(CHR|unix|REG|KQ|PIPE)", x)]
    assert len(kids) == 144 and not extra, (len(kids), extra[:5])


def hangs():
    """A service that does not answer is said to be so, and can be stopped."""
    gmux("ls")
    pid = service_pid()
    os.kill(pid, signal.SIGSTOP)
    t = time.time()
    s = json.loads(gmux("status"))
    assert s["hung"] and time.time() - t < 1.4, (s, time.time() - t)
    gmux("stop")
    wait(lambda: not alive(pid), "still there")


def quiet():
    """One look at git for all sessions in a repository; ending a pipe early is no crash."""
    repo, log = DIR + "/repo", DIR + "/git.log"
    subprocess.run(["git", "init", "-q", repo], check=True)
    os.makedirs(repo + "/sub")
    # Counts how often it is asked.
    open(HOME + "/.local/bin/git", "w").write(f"#!/bin/sh\necho x >> {log}\nexec /usr/bin/git \"$@\"\n")
    os.chmod(HOME + "/.local/bin/git", 0o755)
    for i in range(10):
        gmux("new", "-n", f"g{i}", "-C", repo + ("/sub" if i % 2 else ""), "--", "/bin/sh", "-c", "while :; do echo x; sleep 0.6; done")
    time.sleep(5)
    open(repo + "/new", "w").close()
    wait(lambda: all(s["changes"] == 1 for s in ls().values()), ls)
    n = len(open(log).readlines())
    assert n < 9, f"git was asked {n} times"
    r = subprocess.run(["/bin/sh", "-c", f"{BIN} help | true; {BIN} text g0 | true"], env=ENV, capture_output=True, text=True)
    assert "panic" not in r.stderr, r.stderr


def right_size_at_once():
    """Ghostty makes each terminal 800 x 600 and tells the real size a moment later;
    the app says it in advance, and the program never hears of the first one."""
    new("calm", "--size", "120x41", "--", sys.executable, "-c", "import os, signal, time\nsignal.signal(signal.SIGWINCH, lambda *_: print('now', os.get_terminal_size().columns, flush=True))\nprint('up', flush=True)\nwhile True: time.sleep(9)")
    wait(lambda: "up" in gmux("text", "calm"), "not up")
    ENV["GMUX_SIZE"] = f"{120 * 8 + 9}x{41 * 16 + 9}"
    try: w = Window([BIN, "attach", "calm"], cols=97, rows=34)
    finally: ENV.pop("GMUX_SIZE")
    time.sleep(0.05); w.size(120, 41)
    w.until(b"up"); time.sleep(0.6)
    assert "now 97" not in gmux("text", "calm"), "asked for the small size first"
    w.close()


ALL = [right_size_at_once, quiet, crash, killed_at_start, not_there, broken, draft, send, paste, files, hangs]

if __name__ == "__main__":
    if len(sys.argv) != 2:
        names = sys.argv[1:] or [f.__name__ for f in ALL]
        jobs = [(n, subprocess.Popen([sys.executable, __file__, n], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)) for n in names]
        bad = 0
        for n, p in jobs:
            out = p.communicate()[0]
            bad += p.returncode != 0
            print("BAD" if p.returncode else "ok ", n, out if p.returncode else "")
        sys.exit(bad > 0)
    os.makedirs(HOME + "/.local/bin")
    os.makedirs(HOME + "/v")
    os.makedirs(DIR + "/p.q")
    for k in list(ENV):
        if k.startswith(("ANTHROPIC", "CLAUDE")): ENV.pop(k)
    ENV.update(HOME=HOME, PATH=HOME + "/.local/bin:/usr/bin:/bin:/usr/sbin")
    try:
        {f.__name__: f for f in ALL}[sys.argv[1]]()
    finally:
        if os.path.exists(DIR + "/s.sock"):
            gmux("kill", "--all")
            subprocess.run([BIN, "stop"], env=ENV)
        subprocess.run(["rm", "-r", DIR])
