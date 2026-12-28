#!/usr/bin/env python3
"""Programs work gmux without a person: tests/control.py [gmux.app]"""
import json, os, shutil, signal, subprocess, sys, tempfile, threading, time
import e2e
if len(sys.argv) > 1: e2e.BIN = os.path.abspath(sys.argv[1]) + "/Contents/MacOS/gmux"
from e2e import DIR, ENV, Window, wait
BIN = e2e.BIN

def run(*a, stdin=None):
    r = subprocess.run([BIN, *a], env=ENV, capture_output=True, text=True, input=stdin, timeout=30)
    return r.returncode, r.stdout.rstrip("\n"), r.stderr.strip()
def gmux(*a, **k):
    code, out, err = run(*a, **k)
    assert code == 0, (a, code, err)
    return out
def refused(*a, why=""):
    code, _, err = run(*a)
    assert code == 1 and why in err, (a, code, err)
def new(n, *a): return gmux("new", "-n", n, "-C", "/tmp", "--", *a)
ASK = "printf '\\033]7501;state=blocked:kind=permission:msg=T0s/\\007'; read x; echo got $x; printf '\\033]7501;state=idle\\007'; sleep 99"


def looking():
    new("sh", "/bin/bash", "--norc", "-i")
    me = json.loads(gmux("get", "sh"))
    assert me["name"] == "sh" and gmux("get", "sh", "cwd").endswith("/tmp")
    refused("get", "sh", "nothing", why="there are"); refused("get", "nobody", why="no session")
    gmux("send", "sh", "printf 'a\\nb\\nc\\n'")
    wait(lambda: "\nc\n" in gmux("text", "sh"), "no output")
    assert "c" in gmux("text", "sh", "--last", "2") and len(gmux("text", "sh", "--last", "2").splitlines()) == 2
    s = json.loads(gmux("screen", "sh", "--json"))
    assert s["cols"] == 80 and s["cursor"]["visible"] and s["cursor"]["y"] >= 4 and not s["alternate"], s
    gmux("send", "sh", "printf '\\033[31mred\\033[0m\\n'")
    wait(lambda: "\x1b[" in gmux("screen", "sh", "--ansi"), "no colours")
    gmux("resize", "sh", "133x44"); gmux("send", "sh", "clear; stty size")
    wait(lambda: "44 133" in gmux("screen", "sh"), "not resized")
    refused("resize", "sh", "big")
    w = Window([BIN, "attach", "sh"]); time.sleep(0.4)
    refused("resize", "sh", "90x30", why="decides about its size"); w.close()
    assert json.loads(gmux("spaces", "--json"))["spaces"][0]["name"]
    print("ok  sessions, screens and sizes")


def keys():
    new("cat", "/bin/bash", "-c", "stty raw -echo; printf ready; exec cat -v")
    wait(lambda: "ready" in gmux("screen", "cat"), "no cat")
    gmux("key", "cat", "a", "ctrl+c", "up", "shift+tab", "esc", "f5", "+", "é", "enter")
    wait(lambda: "a^C^[[A^[[Z^[^[[15~+é^M" in gmux("screen", "cat"), gmux("screen", "cat"))
    refused("key", "cat", "x", "hyper+q", why="no key is called hyper+q")
    assert not gmux("screen", "cat").endswith("x"), "half of it was typed"
    new("vi", "/usr/bin/vim", "-N", "-u", "NONE", DIR + "/file")
    wait(lambda: json.loads(gmux("screen", "vi", "--json"))["alternate"], "no vim")
    gmux("key", "vi", "i"); gmux("send", "--no-enter", "vi", "hello"); gmux("key", "vi", "left", "X", "esc", ":", "w", "q", "enter")
    wait(lambda: os.path.exists(DIR + "/file") and open(DIR + "/file").read() == "hellXo\n", "not written")
    gmux("send", "sh", "-", stdin="echo from-$((1+1))-stdin\n")
    wait(lambda: "from-2-stdin" in gmux("text", "sh"), "no stdin")
    print("ok  keys arrive as from a keyboard")


def waiting():
    ENV2 = "PS1='$ '"
    t = time.time()
    code, out, _ = run("wait", "sh", "--state", "working", "--timeout", "0.4")
    assert code == 2 and 0.3 < time.time() - t < 2, (code, out)
    threading.Timer(0.6, lambda: gmux("send", "sh", "echo the-$((40+2))")).start()
    assert run("wait", "sh", "--text", "the-42", "--timeout", "10")[0] == 0
    p = new("job", "/bin/sh", "-c", "printf '\\033]7501;state=working\\007'; sleep 1.2; printf '\\033]7501;state=done\\007'; read x; printf '\\033]7501;state=working\\007'; sleep 1; printf '\\033]7501;state=error\\007'; sleep 99")
    t = time.time()
    assert gmux("wait", p, "--state", "done,error", "--timeout", "10") == "done" and time.time() - t < 3
    t = time.time()
    assert gmux("send", "--wait", p, "go") == "error" and 0.8 < time.time() - t < 3, time.time() - t
    q = new("short", "/bin/sleep", "0.8")
    assert gmux("wait", q, "--timeout", "10") == "ended"
    refused("wait", p, "--state", "hungry", why="no state")
    # Over a service that is replaced meanwhile.
    box = []
    w = threading.Thread(target=lambda: box.append(run("wait", p, "--state", "ended", "--timeout", "15")))
    w.start(); time.sleep(0.3); gmux("restart"); time.sleep(0.5); gmux("kill", p); w.join(20)
    assert box and box[0][:2] == (0, "ended"), box
    print("ok  waiting for states, texts, the end")


def watching():
    p = subprocess.Popen([BIN, "events"], env=ENV, stdout=subprocess.PIPE, text=True)
    got = []
    threading.Thread(target=lambda: [got.append(json.loads(l)) for l in p.stdout], daemon=True).start()
    wait(lambda: got, "no first line"); assert got[0]["event"] == "ready"
    x = new("seen", "/bin/sleep", "99"); gmux("rename", x, "renamed"); gmux("option", "wash", "off"); gmux("kill", x)
    wait(lambda: any(e["event"] == "closed" and e["name"] == "renamed" for e in got), got)
    assert any(e["event"] == "opened" and str(e["id"]) == x for e in got)
    assert any(e["event"] == "changed" and e["now"].get("name") == "renamed" and e["was"]["name"] == "seen" for e in got), got
    assert any(e["event"] == "layout" for e in got)
    p.kill(); p.wait()
    assert gmux("option", "wash") == "off" and gmux("option", "history") == "50000"
    gmux("option", "wash", "on"); refused("option", "wsh", "on", why="no option"); refused("option", "wash", "maybe")
    gmux("option", "history", "20000"); assert gmux("option", "history") == "20000"
    print("ok  events and options")


def approvals():
    """What runs in a session cannot answer for the person, whatever it tries."""
    a = new("asks", "/bin/sh", "-c", ASK)
    s = new("secret", "/bin/bash", "-c", "read -s -p 'Password: ' x; echo; echo len ${#x}; sleep 99")
    agent = new("agent", "/bin/bash", "--norc", "-i")
    wait(lambda: gmux("get", a, "state") == "approval" and gmux("get", s, "secret") == "true", gmux("ls"))
    def inside(line, n=[0]):
        n[0] += 1
        f = f"{DIR}/out{n[0]}"
        gmux("send", agent, f"{line} > {f} 2>&1; echo $? >> {f}.code")
        wait(lambda: os.path.exists(f + ".code") and open(f + ".code").read().strip(), "nothing came back from " + line)
        return int(open(f + ".code").read()), open(f).read()
    # Found by name alone, and it knows where it is.
    code, out = inside("gmux self"); assert code == 0 and json.loads(out)["name"] == "agent", out
    for line in [f"gmux send {a} y", f"gmux send --force {a} y", f"gmux key --force {a} y enter", f"gmux send --force {s} pw", f"(gmux key --force {a} enter)", f"sh -c 'env -u GMUX_SESSION gmux send --force {a} y'"]:
        code, out = inside(line); assert code == 1 and "for the person to answer" in out, (line, code, out)
    code, out = inside("gmux option agents_answer on"); assert code == 1 and "only the person" in out, out
    inside(f"(sleep 0.5; echo y; sleep 0.5) | script -q /dev/null gmux attach {a} & sleep 1.6; kill %1")
    assert "got" not in gmux("text", a) and "len" not in gmux("text", s), "answered"
    # Outside it is the person, who has to mean it.
    refused("send", a, "y", why="--force"); refused("key", s, "x", why="--force")
    # Nor end everything: not all at once, not one by one in a list, not by stopping.
    all = " ".join(str(s["id"]) for s in json.loads(gmux("ls", "--json")))
    was = json.loads(gmux("status"))["pid"]
    for line in ["gmux stop", "gmux restart", "gmux restart --gentle", "gmux kill --all", f"gmux kill {all}", "env -u GMUX_SESSION gmux stop", "sh -c '(gmux kill --all)'"]:
        code, out = inside(line); assert code == 1 and "for the person" in out, (line, code, out)
    code, out = inside("gmux option agents_end on"); assert code == 1 and "only the person" in out, out
    # A service that hangs cannot be asked.
    gmux("send", agent, f"sleep 0.5; gmux stop > {DIR}/hung 2>&1; echo $? >> {DIR}/hung.code"); time.sleep(0.3)
    os.kill(was, signal.SIGSTOP)
    try: wait(lambda: os.path.exists(DIR + "/hung.code") and open(DIR + "/hung.code").read().strip(), "no answer")
    finally: os.kill(was, signal.SIGCONT)
    assert open(DIR + "/hung.code").read().strip() == "1" and "for the person" in open(DIR + "/hung").read(), open(DIR + "/hung").read()
    x = new("extra", "/bin/sleep", "99"); code, out = inside(f"gmux kill {x}"); assert code == 0, out
    assert json.loads(gmux("status"))["pid"] == was and len(json.loads(gmux("ls", "--json"))) == len(all.split())
    gmux("option", "agents_end", "on"); code, out = inside("gmux restart"); assert code == 0, out
    assert json.loads(gmux("status"))["pid"] != was; gmux("option", "agents_end", "off")
    gmux("option", "agents_answer", "on")
    code, out = inside(f"gmux send {a} y"); assert code == 1 and "--force" in out, out
    code, out = inside(f"gmux key --force {a} y enter"); assert code == 0, out
    wait(lambda: "got y" in gmux("text", a), "not answered")
    gmux("option", "agents_answer", "off"); gmux("send", "--force", s, "abc")
    wait(lambda: "len 3" in gmux("text", s), "no password")
    print("ok  approvals and passwords stay with the person")


def tool():
    p = subprocess.Popen([BIN, "mcp"], env=ENV, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    n = [0]
    def ask(method, **params):
        n[0] += 1
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params}) + "\n"); p.stdin.flush()
        r = json.loads(p.stdout.readline()); assert r["id"] == n[0]; return r
    assert ask("initialize", protocolVersion="2025-06-18")["result"]["serverInfo"]["name"] == "gmux"
    p.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
    assert [t["name"] for t in ask("tools/list")["result"]["tools"]] == ["gmux"]
    def call(*a, **k): return ask("tools/call", name="gmux", arguments={"args": list(a), **k})["result"]
    assert "gmux for agents" in call("help", "agent")["content"][0]["text"]
    assert any(s["name"] == "sh" for s in json.loads(call("ls", "--json")["content"][0]["text"]))
    assert not call("send", "sh", "-", stdin="echo by-$((3+4))-tool")["isError"]
    assert not call("wait", "sh", "--text", "by-7-tool", "--timeout", "5")["isError"]
    assert call("get", "nobody")["isError"] and call("events")["isError"] and call()["isError"]
    assert ask("nonsense")["error"]["code"] == -32601
    p.stdin.write("not json\n"); p.stdin.flush(); assert json.loads(p.stdout.readline())["error"]["code"] == -32700
    p.stdin.close(); assert p.wait(5) == 0
    print("ok  the same as a tool for agents")


def app():
    refused("app", why="not open")
    p = subprocess.Popen([os.path.dirname(BIN) + "/gmux-app"], env={**ENV, "GMUX_TEST": "control-socket"}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    def ask(*a): return json.loads(gmux("app", *a))
    try:
        wait(lambda: run("app")[0] == 0 and ask()["connected"], "the app does not answer")
        w = ask()["window"]; assert w["visible"] and w["number"] > 0, w
        ask("select", "sh"); wait(lambda: ask().get("session") == int(gmux("get", "sh", "id")), ask())
        ask("frame", "80", "90", "900", "600"); w = ask()["window"]; assert (w["x"], w["y"], w["width"], w["height"]) == (80, 90, 900, 600), w
        ask("sidebar", "off"); wait(lambda: not ask()["window"]["sidebar"], "still there"); ask("sidebar", "on"); wait(lambda: ask()["window"]["sidebar"], "not back")
        names = {c["title"] for c in ask("commands")}
        assert {"New Session…", "Settings…", "Split Right…"} & names and len(names) > 25, sorted(names)
        assert any(c["title"] == "Scrollback" for c in ask("commands", "Settings…"))
        ask("run", "settings", "scrollback", "30 000"); wait(lambda: gmux("option", "history") == "30000", gmux("option", "history"))
        assert ask("run", "Settings…")["for"] == "Settings"
        ask("run", "Settings…", "Animations"); wait(lambda: gmux("option", "animation") == "off", "not switched")
        ask("run", "color pink"); wait(lambda: '"color":"pink"' in gmux("spaces", "--json"), "no colour")
        ask("run", "space Robots", ); wait(lambda: "Robots" in gmux("spaces"), "no space")
        ask("space", "robots"); wait(lambda: ask()["space"]["name"] == "Robots", ask()); refused("app", "space", "nowhere", why="no space")
        refused("app", "run", "Make Coffee", why="nothing is called"); refused("app", "dance", why="no command")
        refused("app", "run", "Settings…", "Agents may answer for you", why="only the person")
        # Something else chosen while a space is made: the window stays there.
        for i in range(12):
            ask("run", f"space Late{i}"); wait(lambda: f'"Late{i}"' in gmux("spaces", "--json"), "no space")
            ask("select", "sh"); time.sleep(0.12); assert ask().get("session") == int(gmux("get", "sh", "id")), (i, ask())
        # What runs in a session cannot end all of them by way of the window.
        def inside(*a):
            f = f"{DIR}/app{time.time()}"; line = " ".join("'" + x + "'" for x in a)
            gmux("send", "sh", f"gmux app {line} > {f} 2>&1; echo $? >> {f}.code"); wait(lambda: os.path.exists(f + ".code") and open(f + ".code").read().strip(), "nothing back")
            return int(open(f + ".code").read()), open(f).read()
        n = len(json.loads(gmux("ls", "--json")))
        for w in ["End All Sessions…", "Quit gmux Completely…"]:
            code, out = inside("run", w); assert code == 1 and "for the person" in out, (w, code, out); assert "dialog" not in ask()
        ask("run", "End All Sessions…"); wait(lambda: "dialog" in ask(), "no dialog")
        code, out = inside("dialog", f"End {n} Sessions"); assert code == 1 and "for the person" in out, out
        code, out = inside("dialog", "Cancel"); assert code == 0, out
        wait(lambda: "dialog" not in ask(), "still asks"); assert len(json.loads(gmux("ls", "--json"))) == n
        refused("app", "run", "Settings…", "Agents may end everything", why="only the person")
        # A private tab.
        ask("run", "Make Tab Private"); wait(lambda: ask().get("locked"), "not locked"); ask("run", "Unlock This Tab…"); assert ask()["locked"]
        assert [c["detail"] for c in ask("commands") if c["title"] == "sh"] == ["Private · Home"], ask("commands")
        t = ask()["tab"]; gmux("edit", json.dumps({"op": "set", "id": t, "private": False})); wait(lambda: "locked" not in ask(), "still locked")
        # A dialog is read and answered.
        x = new("busy", "/bin/sleep", "99"); wait(lambda: ask("select", "busy") and ask().get("session") == int(x), ask())
        ask("run", "End Session “busy”"); wait(lambda: "dialog" in ask(), "no dialog")
        assert "End Session" in ask("dialog")["buttons"], ask("dialog")
        ask("dialog", "Cancel"); wait(lambda: "dialog" not in ask(), "still asks"); assert x in [str(s["id"]) for s in json.loads(gmux("ls", "--json"))]
        ask("run", "end session busy"); wait(lambda: "dialog" in ask(), "no dialog"); ask("dialog", "End Session")
        wait(lambda: x not in [str(s["id"]) for s in json.loads(gmux("ls", "--json"))], "not ended")
        # Many at once, and one that says nothing.
        import socket
        dead = [socket.socket(socket.AF_UNIX) for _ in range(5)]
        for d in dead: d.connect(DIR + "/s.app.sock")
        ts = [threading.Thread(target=ask) for _ in range(20)]
        t = time.time(); [x.start() for x in ts]; [x.join() for x in ts]; assert time.time() - t < 5
        assert p.poll() is None
        print("ok  the window, everything in ⌘K, dialogs")
    finally:
        p.kill(); p.wait(); subprocess.run(["defaults", "delete", "gmux-test"], capture_output=True)


if __name__ == "__main__":
    try:
        looking(); keys(); waiting(); watching(); approvals(); tool()
        if len(sys.argv) > 1: app()
    finally:
        subprocess.run([BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
