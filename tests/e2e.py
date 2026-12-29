#!/usr/bin/env python3
"""Runs the real service on a private socket: persistence, then measurements.
usage: tests/e2e.py [check|restart|refresh|stress|measure]   (all by default)"""
import fcntl, json, os, pty, re, select, signal, statistics, struct, subprocess, sys, tempfile, termios, time, tty

BIN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../target/release/gmux")
DIR = tempfile.mkdtemp(prefix="gmux-e2e-", dir="/tmp")
# In a session of gmux its own programs come first in PATH, and are not the ones to test.
os.environ["PATH"] = ":".join(p for p in os.environ["PATH"].split(":") if "gmux.app" not in p)
ENV = {**os.environ, "GMUX_SOCKET": DIR + "/s.sock", "TERM": "xterm-256color"}


def gmux(*a):
    r = subprocess.run([BIN, *a], env=ENV, capture_output=True, text=True, timeout=120)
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

    def size(self, cols, rows):
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("4H", rows, cols, cols * 8, rows * 16))
        os.kill(self.pid, signal.SIGWINCH)

    def close(self, sig=signal.SIGKILL):
        os.kill(self.pid, sig)
        os.waitpid(self.pid, 0)
        os.close(self.fd)


def wait(f, what, secs=10):
    end = time.time() + secs
    while not f():
        assert time.time() < end, what() if callable(what) else what
        time.sleep(0.02)


def service_pid(sock=None):
    out = subprocess.run(["lsof", "-t", sock or ENV["GMUX_SOCKET"]], capture_output=True, text=True).stdout.split()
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
    w.size(120, 40)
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

    s = gmux("new", "/bin/sh", "-c", "stty -echo; printf Password:; read x; stty echo; echo got ${#x}; sleep 9")
    def secret(): return next(i for i in json.loads(gmux("ls", "--json")) if str(i["id"]) == s)["secret"]
    wait(secret, "a password prompt not noticed", 3)
    r = subprocess.run([BIN, "send", s, "ls"], env=ENV, capture_output=True, text=True)
    assert r.returncode != 0 and "password" in r.stderr, r
    gmux("send", s, "--force", "abc")
    wait(lambda: "got 3" in gmux("text", s) and not secret(), "still secret", 3)
    gmux("kill", s)
    import ctypes
    pid = service_pid()
    assert ctypes.CDLL(None).responsibility_get_pid_responsible_for_pid(pid) == pid, "permissions would go to whoever started it"
    print("ok  notices passwords, and answers for its programs itself")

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


def restart():
    """Sessions come back, and what was deleted meanwhile does no harm."""
    import glob, shutil
    home, cid = DIR + "/home", "3dc2498f-64f6-40b3-8aad-5d1da531b67c"
    os.makedirs(home + "/bin")
    for d in "abc": os.makedirs(f"{DIR}/{d}")
    # Stands in for Claude: a conversation on disk, then it waits.
    open(home + "/bin/claude", "w").write(f"""#!/bin/bash
[ -n "$GMUX_FAKE" ] || GMUX_FAKE=1 exec -a claude /bin/bash "$0" "$@"
echo "args: $*"; while [ $# -gt 0 ]; do [ "$1" = --resume ] && id=$2; shift; done; id=${{id:-{cid[:-6]}$(printf %06d $$)}}
mkdir -p ~/.claude/sessions ~/.claude/projects/p; echo "{{\\"sessionId\\":\\"$id\\"}}" > ~/.claude/sessions/$$.json; echo x > ~/.claude/projects/p/$id.jsonl
trap 'exit 143' TERM; while IFS= read -r l; do printf "$l"; done
""")
    os.chmod(home + "/bin/claude", 0o755)
    ENV.update(HOME=home, PATH=home + "/bin:/usr/bin:/bin:/usr/sbin", TERM="xterm-256color")
    ENV.pop("CLAUDE_CONFIG_DIR", None)

    def ls(): return {i["name"]: i for i in json.loads(gmux("ls", "--json"))}
    def watch():
        p = subprocess.Popen([BIN, "watch"], env=ENV, stdout=subprocess.PIPE)
        try: return json.loads(p.stdout.readline())
        finally:
            p.kill()
            p.wait()
    def gone(pid):
        try: os.kill(pid, 0)
        except ProcessLookupError: return True
    def stop(sig=signal.SIGTERM):
        pid = service_pid()
        # With only one of them gone everything would go on, see keep.py.
        if sig == signal.SIGKILL: os.kill(service_pid(DIR + "/s.keep.sock"), sig)
        os.kill(pid, sig)
        wait(lambda: gone(pid), "service does not end")
    def saved(): return {x["name"] or os.path.basename(x["cwd"]): x for x in json.load(open(DIR + "/s.sessions.json"))}

    stop()
    gmux("new", "-n", "one", "-C", DIR + "/a", "--agent", "claude")
    gmux("new", "-n", "two", "-C", DIR + "/b", "--agent", "claude")
    gmux("new", "-n", "sh", "-C", DIR + "/c", "--agent", "shell")
    gmux("new", "-n", "deploy", "-C", DIR + "/c", "--", "/bin/sh", "-c", f"echo x >> {DIR}/deployed; sleep 99")
    gmux("edit", json.dumps({"op": "join", "session": ls()["two"]["id"], "with": ls()["one"]["id"], "down": True}))
    wait(lambda: ls()["one"]["resumes"] and ls()["two"]["resumes"], gmux("text", "one") + str(glob.glob(home + "/.claude/*/*")) + subprocess.run("ps -axo pid,ppid,pgid,args | grep " + DIR, shell=True, capture_output=True, text=True).stdout)
    gmux("send", "sh", f"cd {DIR}/b; claude")
    wait(lambda: ls()["sh"]["agent"] == "claude" and ls()["sh"]["resumes"], ls())
    gmux("send", "one", "\\033]7501;state=working\\007")
    wait(lambda: ls()["one"]["state"] == "working" and saved()["one"]["working"], ls())
    before, spaces = saved(), gmux("spaces")
    assert not any("SECRET" in json.dumps(x) or set(x["env"]) - {"TERM", "TERMINFO", "COLORTERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "GHOSTTY_RESOURCES_DIR", "LANG", "HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR"} for x in before.values()), before

    def same(what):
        wait(lambda: all(f"--resume {before[n]['conversation']}" in gmux("text", n) for n in ("one", "two", "sh")), (what, gmux("text", "one"), gmux("text", "sh")))
        assert gmux("spaces") == spaces, (what, gmux("spaces"), spaces)
    stop()
    same("after stop")
    assert ls()["one"]["message"] == "Interrupted by a restart" and ls()["one"]["state"] == "error", ls()["one"]
    assert ls()["two"]["state"] == "idle" and ls()["sh"]["cwd"].endswith("/b"), ls()
    assert open(DIR + "/deployed").read() == "x\n", "ran a command again by itself"
    print("ok  conversations, shells and splits come back; other commands are not run again")
    wait(lambda: saved()["sh"]["agent"] == "claude" and all(i["resumes"] for n, i in ls().items() if n != "deploy"), saved())
    stop(signal.SIGKILL)
    same("after kill -9")
    print("ok  also after the service was killed")

    # A shutdown stops the programs first, and us a moment later.
    wait(lambda: all(i["resumes"] and i["agent"] for n, i in ls().items() if n != "deploy"), ls())
    time.sleep(.5)
    for i in ls().values():
        for p in [i["pid"], *map(int, subprocess.run(["pgrep", "-P", str(i["pid"])], capture_output=True, text=True).stdout.split())]:
            try: os.kill(p, signal.SIGKILL)
            except ProcessLookupError: pass
    time.sleep(.4)     # three seconds are what a plain command is kept for
    stop()
    same("after a shutdown")
    print("ok  also after a shutdown that stops the programs first")

    gmux("edit", json.dumps({"op": "option", "key": "carry_on", "on": True}))
    gmux("send", "one", "--force", "\\033]7501;state=working\\007")
    wait(lambda: saved()["one"]["working"], saved())
    stop()
    wait(lambda: "while you were working" in gmux("text", "one"), gmux("text", "one"))
    assert "while you were working" not in gmux("text", "two")
    print("ok  carries on when asked to, and only what was at work")

    # Things that are not there any more.
    wait(lambda: all(i["resumes"] for n, i in ls().items() if n != "deploy"), ls())
    time.sleep(.5)
    stop()
    os.rename(DIR + "/a", DIR + "/away")
    os.remove(f"{home}/.claude/projects/p/{before['two']['conversation']}.jsonl")
    wait(lambda: ls()["one"]["state"] == "error" and "not there any more" in ls()["one"]["message"], ls())
    wait(lambda: "args:" in gmux("text", "two"), gmux("text", "two"))
    assert "--resume" not in gmux("text", "two"), gmux("text", "two")
    stop()
    os.rename(DIR + "/away", DIR + "/a")
    wait(lambda: f"--resume {before['one']['conversation']}" in gmux("text", "one"), lambda: (ls()["one"], gmux("text", "one")))
    r = subprocess.run([BIN, "new", "-C", DIR + "/nope"], env=ENV, capture_output=True, text=True)
    assert r.returncode == 1 and "is not there" in r.stderr, r
    os.remove(home + "/bin/claude")
    x = gmux("new", "-n", "none", "-C", DIR + "/a", "--agent", "claude")
    wait(lambda: "not installed" in ls()["none"]["message"], ls())
    gmux("kill", x)
    print("ok  missing folder, conversation, program: said so, and back once it is there")

    pid, n = service_pid(), len(ls())
    os.makedirs(DIR + "/own")
    old, ENV["GMUX_SOCKET"] = ENV["GMUX_SOCKET"], DIR + "/own/s.sock"
    s = gmux("new", "-n", "kept", "-C", DIR + "/c", "--", "/bin/sh", "-c", "sleep 99")
    pid = service_pid()
    # In one step: the service puts things back at once.
    os.rename(DIR + "/own", DIR + "/own-gone")
    wait(lambda: os.path.exists(DIR + "/own/s.sock"), "no new door")
    assert service_pid() == pid and "kept" in ls() and "deleted or moved" in watch()["problems"][0], watch()
    gmux("dismiss")
    assert not watch()["problems"]
    assert os.path.exists(DIR + "/own/s.layout.json")
    gmux("edit", json.dumps({"op": "add_space", "name": "Precious"}))
    stop()
    gmux("ls"); stop()
    open(DIR + "/own/s.layout.json", "w").write("{broken")
    open(DIR + "/own/s.sessions.json", "w").write("[1,")
    assert "Precious" in gmux("spaces") and len(watch()["problems"]) == 4 and "kept" in ls(), watch()
    assert len(glob.glob(DIR + "/own/*damaged*")) == 2
    stop()
    ENV["GMUX_SOCKET"] = old
    print("ok  own folder deleted, own files damaged: goes on, and nothing is thrown away")

    gmux("edit", json.dumps({"op": "option", "key": "resume", "on": False}))
    stop()
    assert not ls()
    print("ok  nothing comes back when that is off")


# As much of Claude as an update depends on.
CLAUDE = r"""#!/bin/bash
[ -n "$GMUX_FAKE" ] || GMUX_FAKE=1 exec -a claude /bin/bash "$0" "$@"
v=$(basename "$(readlink ~/.local/bin/claude)"); a="$*"
while [ $# -gt 0 ]; do [ "$1" = --resume ] && id=$2; shift; done
id=${id:-3dc2498f-64f6-40b3-8aad-$(printf %012d $$)}
d=~/.claude/projects/$(pwd | sed 's/[^a-zA-Z0-9]/-/g'); mkdir -p ~/.claude/sessions "$d"
note() { echo "{\"sessionId\":\"$id\",\"version\":\"$v\",\"status\":\"$1\",\"startedAt\":$(date +%s)000}" > ~/.claude/sessions/$$.json; }
note idle; [ -s "$d/$id.jsonl" ] || echo '{"type":"permission-mode","permissionMode":"plan"}' > "$d/$id.jsonl"
trap 'rm ~/.claude/sessions/$$.json; echo BYE; exit 143' TERM
echo "v$v args: $a"; printf '\\033]7501;state=done\\007\n❯ '
while IFS= read -r l; do case "$l" in busy) note shell;; watch) echo '{"type":"assistant","timestamp":"2099-01-01T00:00:00.000Z","message":{"content":[{"type":"tool_use","name":"Monitor"}]}}' >> "$d/$id.jsonl";; esac; echo "got $l"; printf '\n❯ '; done
""".replace("\\\\", "\\")


def refresh():
    """A new version of Claude goes under the sessions that wait, unseen."""
    home, script = DIR + "/fresh", CLAUDE
    os.makedirs(home + "/.local/bin")
    os.makedirs(home + "/v")
    os.makedirs(DIR + "/p.q")
    def install(v):
        f = f"{home}/v/{v}"
        open(f, "w").write(script)
        os.chmod(f, 0o755)
        os.utime(f, (time.time() - 99,) * 2)
        os.symlink(f, home + "/new")
        os.rename(home + "/new", home + "/.local/bin/claude")
    install("2.0.9")
    subprocess.run([BIN, "stop"], env=ENV)
    ENV.update(HOME=home, PATH=home + "/.local/bin:/usr/bin:/bin:/usr/sbin")
    ENV.pop("CLAUDE_CONFIG_DIR", None)
    def ls(): return {i["name"]: i for i in json.loads(gmux("ls", "--json"))}
    claude = home + "/.local/bin/claude"
    # Straight, as the app does it, typed into a shell, and those that must be left alone.
    alone = lambda n, *a: gmux("new", "-n", n, "-C", DIR + "/p.q", "--", *a)
    for n, line in {"straight": "claude --model opus --permission-mode plan first words", "odd": "claude --worktree x", "job": "claude", "watching": "claude", "draft": "claude"}.items():
        alone(n, *line.split())
    for n, line in {"typed": "claude --verbose", "more": f"claude; touch {DIR}/next", "vars": "SOME=1 claude"}.items():
        alone(n, "/bin/bash", "--norc", "-i")
        gmux("send", n, line)
    alone("script", "/bin/bash", "-c", f"claude; touch {DIR}/next")
    wait(lambda: all("v2.0.9" in gmux("text", n) for n in ls()) and all(i["agent"] == "claude" and i["resumes"] for i in ls().values()), ls())
    assert gmux("refresh") == "", "nothing newer yet"
    gmux("send", "job", "busy")
    gmux("send", "watching", "watch")
    w, d = Window([BIN, "attach", "straight"]), Window([BIN, "attach", "draft"])
    os.write(d.fd, b"half a thought")
    d.until(b"half a thought")
    w.until("❯".encode())
    install("2.0.10")
    time.sleep(3.2)
    before, seen = ls(), len(w.seen)
    p = subprocess.Popen([BIN, "refresh"], env=ENV, stdout=subprocess.PIPE, text=True)
    wait(lambda: not os.path.exists(f"{home}/.claude/sessions/{0}") and "v2.0.10" in gmux("text", "straight") or time.sleep(0.01), "no new one", 15)
    os.write(w.fd, b"meanwhile\r")
    said = dict(l.split(": ", 1) for l in p.communicate(timeout=60)[0].splitlines())
    assert said["straight"] == said["typed"] == "now 2.0.10", said
    assert "background" in said["job"] and "watches" in said["watching"] and "not sent" in said["draft"] and "repeated" in said["odd"], said
    assert all("something else when it ends" in said[n] for n in ("more", "vars", "script")) and not os.path.exists(DIR + "/next"), said
    w.until(b"got meanwhile")
    new = w.seen[seen:]
    # The end of the first picture may still have been on its way.
    old, reset, _ = new.partition(b"\x1bc")
    assert reset and not re.sub(rb"\x1b\[[0-9;?]*[A-Za-z]", b"", old).strip() and b"BYE" not in new, new[:300]
    t = gmux("text", "straight")
    assert "args: --model opus --permission-mode plan --settings" in t and "first words" not in t, t
    assert "args: --verbose --settings" in gmux("text", "typed"), gmux("text", "typed")
    now = ls()
    assert all(now[n]["state"] == before[n]["state"] and now[n]["since"] == before[n]["since"] for n in ("typed", "odd", "draft")), (before, now)
    assert all("v2.0.9" in gmux("text", n) for n in ("odd", "job", "watching", "draft", "more", "vars", "script"))
    print("ok  a new version goes under those that wait; the picture stands still and no key is lost")
    w.close()
    d.close()
    # One that cannot start must not take the conversation with it silently.
    install("2.0.11")
    open(home + "/v/2.0.11", "w").write("#!/bin/bash\necho broken; exit 3\n")
    os.utime(home + "/v/2.0.11", (time.time() - 99,) * 2)
    said = gmux("refresh")
    assert "typed: Claude in typed did not come back" in said and "claude --resume" in said, said
    print("ok  one that does not start is reported, with the way back")


def stress(secs=8):
    """Everything at the same time for a few seconds: it must never stand still."""
    import socket, struct
    for i in range(4):
        gmux("new", "-n", f"s{i}", "-C", "/tmp", "--", "/bin/bash", "--norc", "-i")
    ids = [str(i["id"]) for i in json.loads(gmux("ls", "--json"))]
    # Straight to the socket: starting the program each time is a hundred times slower.
    def again(*steps):
        c = socket.socket(socket.AF_UNIX)
        c.settimeout(5)
        c.connect(ENV["GMUX_SOCKET"])
        end, k = time.time() + secs, 0
        def exactly(n):
            b = b""
            while len(b) < n: b += c.recv(n - len(b))
            return b
        while time.time() < end:
            for a in steps:
                body = json.dumps(a).replace("#", str(k)).encode()
                c.sendall(struct.pack("<BI", 1, len(body)) + body)
                exactly(struct.unpack("<BI", exactly(5))[1])
                k += 1
        return k
    size = {"cols": 80, "rows": 24, "width": 0, "height": 0}
    new = {"do": "new", "name": "x", "command": ["/bin/sh", "-c", "exit 3"], "cwd": "/tmp", "env": {}, "size": size, "hold": True}
    jobs = [[{"do": "rename", "session": i, "name": ""}, {"do": "rename", "session": i, "name": "n#"}] for i in ids]
    jobs += [[{"do": "list"}]] * 3 + [[{"do": "text", "session": ids[0]}], [{"do": "refresh"}], [{"do": "send", "session": ids[1], "text": "cd /; cd /tmp", "enter": True}],
        [new, {"do": "kill", "sessions": ["x"]}], [{"do": "seen", "session": ids[2]}, {"do": "rename", "session": "n1", "name": "s1"}]]
    r, w = os.pipe()
    for a in jobs:
        if os.fork() == 0:
            try: os.write(w, f"{again(*a)}\n".encode())
            except BaseException as e: os.write(w, f"{type(e).__name__} {e} at {json.dumps(a)[:90]}\n".encode())
            finally: os._exit(0)
    os.close(w)
    for _ in jobs: os.wait()
    said = os.read(r, 65536).decode().splitlines()
    bad = [x for x in said if not x.isdigit()]
    if bad: subprocess.run(["sample", str(service_pid()), "1", "-mayDie", "-file", "/tmp/gmux-stuck.txt"], capture_output=True)
    assert not bad, f"stands still, see /tmp/gmux-stuck.txt: {bad}"
    pid = service_pid()
    os.kill(pid, signal.SIGTERM)
    def gone():
        try: os.kill(pid, 0)
        except ProcessLookupError: return True
    wait(gone, "does not end")
    gmux("kill", "--all")
    print(f"ok  {sum(map(int, said))} things at the same time, and still answers")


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
    time.sleep(5)        # until the history is packed
    fp = subprocess.run(["footprint", str(pid)], capture_output=True, text=True).stdout
    fp = next((l.strip() for l in fp.splitlines() if "Footprint:" in l), "?")
    a = cpu()
    time.sleep(15)
    print(f"15 sessions with full scrollback: {fp}")
    print(f"idle CPU       {(cpu() - a) / 15 * 100:.2f} % over 15 s")
    t = time.time()
    w = Window([BIN, "attach", ids[7]])
    # Not with `until`: looking through megabytes again and again takes longer than all the rest.
    while b"19999 the quick" not in w.seen: w.seen = w.seen[-100:] + os.read(w.fd, 65536)
    print(f"reopen a session with full scrollback: {(time.time() - t) * 1000:.0f} ms")
    w.close()
    for i in ids:
        gmux("kill", i)


if __name__ == "__main__":
    what = sys.argv[1:] or ["check", "restart", "refresh", "stress", "measure"]
    try:
        gmux("ls")
        for w in what:
            {"check": check, "restart": restart, "refresh": refresh, "stress": stress, "measure": measure}[w]()
    finally:
        try:
            os.kill(service_pid(), signal.SIGTERM)
        except (IndexError, ProcessLookupError):
            pass
        subprocess.run(["rm", "-rf", DIR])
