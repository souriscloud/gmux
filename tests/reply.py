#!/usr/bin/env python3
"""Answers to what an agent wrote last, and sessions that come back, fork or
begin with a task: tests/reply.py [names]. The agents are made up: they note
what they were started with and every byte that comes."""
import json, os, shutil, subprocess, sys, time
import e2e
from e2e import DIR, wait
BIN, HOME = e2e.BIN, DIR + "/home"
ENV = {**e2e.ENV, "HOME": HOME, "SHELL": "/bin/bash", "CLAUDE_CONFIG_DIR": HOME + "/.claude", "CODEX_HOME": HOME + "/.codex"}
ID = "0a1b2c3d-0000-4000-8000-00000000000%d"

# Says who it is and what its conversation is, as Claude does, then echoes a field.
AGENT = r"""#!/bin/bash
printf '%s\0' "$@" >"$HOME/args"; cat "$HOME/id" >"$HOME/mine.$$"; id=$(cat "$HOME/id"); mkdir -p "$CLAUDE_CONFIG_DIR/sessions" "$CLAUDE_CONFIG_DIR/projects/p"
echo "{\"sessionId\":\"$id\",\"version\":\"1.0.0\",\"status\":\"idle\",\"startedAt\":1}" >"$CLAUDE_CONFIG_DIR/sessions/$$.json"
f="$CLAUDE_CONFIG_DIR/projects/p/$id.jsonl"; touch "$f"
say() { printf '{"type":"assistant","message":{"id":"%s","content":[{"type":"text","text":"%s"}]}}\n' "$RANDOM$RANDOM" "$1" >>"$f"; screen "$1"; }
screen() { printf '\033[2J\033[H⏺ %s\r\n\r\n────────────────────\r\n❯ %b\r\n────────────────────\r\n\033]7501;state=done\007' "$1" "$(cat "$HOME/field" 2>/dev/null)"; }
stty raw -echo; say "$(cat "$HOME/says")"
while IFS= read -r -n1 -d '' c; do printf %s "$c" >>"$HOME/log.$id"; [ -f "$HOME/more" ] && { rm "$HOME/more"; say "And now something else, all right?"; }
  [ -f "$HOME/more.$id" ] && { t=$(cat "$HOME/more.$id"); rm "$HOME/more.$id"; printf '\033]7501;state=working\007'; sleep 0.4; say "$t"; }
  [ -f "$HOME/block.$id" ] && { t=$(cat "$HOME/block.$id"); rm "$HOME/block.$id"; printf "$t"; }; done
"""


def run(*a, env=ENV):
    r = subprocess.run([BIN, *a], env=env, capture_output=True, text=True, timeout=40)
    return r.returncode, r.stdout.strip(), r.stderr.strip()
def gmux(*a):
    code, out, err = run(*a)
    assert code == 0, (a, code, err)
    return out
def put(name, text): open(f"{HOME}/{name}", "w").write(text)
def read(name): return open(f"{HOME}/{name}").read() if os.path.exists(f"{HOME}/{name}") else ""
def get(s): return json.loads(gmux("get", s))
def args(): return read("args").split("\0")[:-1]


def start(name, says, n, *more, agent="claude"):
    put("says", says); put("id", ID % n); put("args", "")
    s = gmux("new", "--agent", agent, "-n", name, "-C", "/tmp", *more)
    wait(lambda: get(s)["state"] == "done", f"{name} does not stop: " + gmux("screen", s))
    return s


def replies():
    s = start("api", "All tests pass. Shall I push it to the main branch?", 1)
    wait(lambda: get(s)["asks"], "no question seen")
    q = json.loads(gmux("said", s))
    assert q["asks"] and q["text"].endswith("main branch?"), q
    assert run("reply", s, "0" * 16, "yes")[0] == 1 and read("log." + ID % 1) == ""
    assert run("reply", s, q["id"], "  ")[0] == 1
    assert run("reply", s, q["id"], "Yes, do it\x1b[31m") == (0, "", "")
    wait(lambda: read("log." + ID % 1).endswith(("\r", "\n")), repr(read("log." + ID % 1)))
    assert read("log." + ID % 1)[:-1] == "Yes, do it[31m", repr(read("log." + ID % 1))
    code, _, err = run("reply", s, q["id"], "Yes, do it")
    assert code == 1 and "already" in err, err
    # It went on; what is meant for the one before must not reach the next.
    put("more", ""); gmux("send", s, "--no-enter", "x"); time.sleep(0.5)
    p = json.loads(gmux("said", s)); assert p["id"] != q["id"]
    # And something stands in its field.
    put("field", "half a thou"); put("more", ""); gmux("send", s, "--no-enter", "x"); time.sleep(0.5)
    code, _, err = run("reply", s, p["id"], "yes"); assert code == 1 and "gone on" in err, err
    r = json.loads(gmux("said", s))
    code, _, err = run("reply", s, r["id"], "yes"); assert code == 1 and "not sent" in err, err
    # A suggestion of the agent itself is no such thing.
    put("field", r"\033[2mtry this\033[0m"); put("more", ""); gmux("send", s, "--no-enter", "x"); time.sleep(0.5)
    assert run("reply", s, json.loads(gmux("said", s))["id"], "yes")[0] == 0
    # Looked at, and it stops again with a question within the same second.
    wait(lambda: read("log." + ID % 1).count("yes") == 1, ""); os.remove(HOME + "/field"); time.sleep(0.5)
    def goes_on(text): put("more." + ID % 1, text); gmux("send", s, "--no-enter", "x")
    for _ in range(3):
        time.sleep((0.62 - time.time()) % 1); goes_on("The first of it is ready now.")
        time.sleep((0.1 - time.time()) % 1); gmux("seen", s)
        time.sleep(0.27); goes_on("That is finished as well. Shall I clean up?"); time.sleep(1.4)
        assert get(s)["asks"], "a quick question went unheard"
    t = start("done", "It is all done and pushed.", 2); time.sleep(0.6)
    assert not get(t)["asks"] and json.loads(gmux("said", t))["asks"] is False
    gmux("kill", s, t)
    print("ok  a reply goes to what was read, or nowhere")


def marks():
    s = start("mark", "It is all done and pushed.", 3)
    gmux("mark", s); assert get(s)["marked"], "not when it was done anyway"
    gmux("seen", s); assert get(s)["state"] == "idle" and not get(s)["attention"]
    gmux("mark", s); i = get(s)
    assert i["marked"] and i["attention"] and i["state"] == "done", i
    # With finished work not calling, what was marked still does.
    gmux("option", "finished", "off"); assert get(s)["attention"]; gmux("option", "finished", "on")
    gmux("seen", s); i = get(s); assert not i["marked"] and not i["attention"] and i["state"] == "idle", i
    gmux("kill", s)
    print("ok  marked until someone was there")


def back():
    s = start("back", "It is all done and pushed.", 4, "--", "--model", "opus")
    assert args()[:2] == ["--model", "opus"], args()
    time.sleep(0.6)
    space = gmux("edit", '{"op":"add_space","name":"Work"}')
    tab = [t for x in json.loads(gmux("spaces", "--json"))["spaces"] for t in x["items"] if (t["root"] or {}).get("session") == int(s)][0]["id"]
    gmux("edit", json.dumps({"op": "move", "id": tab, "space": int(space)})); gmux("edit", json.dumps({"op": "set", "id": tab, "private": True, "color": "pink"}))
    gmux("kill", s); wait(lambda: run("get", s)[0] == 1, "it does not end")
    e = json.loads(gmux("ended"))
    assert e[0]["private"] and e[0]["name"] == "Private" and e[0]["cwd"] == e[0]["agent"] == "", e[0]
    # Also after the service was gone.
    gmux("stop"); gmux("ls")
    assert json.loads(gmux("ended"))[0]["key"] == e[0]["key"]
    n = gmux("reopen"); wait(lambda: get(n)["state"] == "done", "not back")
    assert args()[:2] == ["--model", "opus"] and args()[-2:] == ["--resume", ID % 4], args()
    x = [x for x in json.loads(gmux("spaces", "--json"))["spaces"] if x["name"] == "Work"][0]["items"][0]
    assert x["root"]["session"] == int(n) and x["private"] and x["color"] == "pink" and get(n)["name"] == "back", x
    assert all(y["key"] != e[0]["key"] for y in json.loads(gmux("ended")))
    # A command that only showed something is not worth it, a shell is.
    before = len(json.loads(gmux("ended")))
    c = gmux("new", "-n", "log", "-C", "/tmp", "--", "sleep", "60"); gmux("kill", c); wait(lambda: run("get", c)[0] == 1, "")
    assert len(json.loads(gmux("ended"))) == before
    c = gmux("new", "-n", "sh", "-C", "/usr"); time.sleep(0.6); gmux("kill", c); wait(lambda: run("get", c)[0] == 1, "")
    assert json.loads(gmux("ended"))[0]["cwd"] == "/usr"
    c = gmux("reopen"); assert get(c)["cwd"] == "/usr"; gmux("kill", c)
    assert run("reopen", "12345")[0] == 1
    gmux("kill", n)
    print("ok  what ended comes back where it was")


def forks():
    s = start("one", "It is all done and pushed.", 5); time.sleep(0.6)
    put("id", ID % 6)
    n = gmux("fork", s); wait(lambda: "--fork-session" in args(), args())
    assert args()[-3:] == ["--resume", ID % 5, "--fork-session"], args()
    tab = [t for x in json.loads(gmux("spaces", "--json"))["spaces"] for t in x["items"] if t["root"] and t["root"]["parts"]]
    assert sorted(p["session"] for p in tab[-1]["root"]["parts"]) == sorted([int(s), int(n)])
    sh = gmux("new", "-C", "/tmp"); assert run("fork", sh)[0] == 1
    gmux("kill", s, n, sh)
    print("ok  a fork beside it, in the same conversation")


def tasks():
    words = "it's \"$HOME\" `x` \\ a\\\\b\n--second line; $(rm)"
    for sh in ["/bin/bash", "/bin/zsh", *[p for p in ["/opt/homebrew/bin/fish", "/usr/local/bin/fish"] if os.path.exists(p)]]:
        ENV["SHELL"] = sh
        for how in (["--prompt", words], [words]):
            s = start("task", "It is all done and pushed.", 7, *how)
            assert args()[-2:] == ["--", words], (sh, args())
            gmux("kill", s)
    ENV["SHELL"] = "/bin/bash"
    s = start("both", "It is all done and pushed.", 7, "fix it", "--", "--model", "opus")
    assert args()[:2] == ["--model", "opus"] and args()[-2:] == ["--", "fix it"], args()
    # By name, beside it; and nothing is dropped without a word.
    n = gmux("new", "--split", "both", "-C", "/tmp"); gmux("kill", s, n)
    for bad in (["--agent", "claude", "--model", "opus"], ["--agent", "shell", "hello"], ["--prompt", "x"], ["--split", "nobody"]):
        assert run("new", *bad)[0] == 1, bad
    print("ok  a first task arrives as it was written, in every shell")


def options():
    put("says", "x"); put("id", ID % 8)
    s = gmux("new", "--agent", "codex", "-n", "cx", "-C", "/tmp", "--", "-s", "read-only", "-m", "x1", "-c", "key=secret"); time.sleep(1.2)
    f = json.load(open(DIR + "/s.sessions.json")) if os.path.exists(DIR + "/s.sessions.json") else json.load(open(e2e.ENV["GMUX_SOCKET"].rsplit(".", 1)[0] + ".sessions.json"))
    x = [x for x in f if x["name"] == "cx"][0]
    assert x["options"] == ["-s", "read-only", "-m", "x1"] and x["partial"] and "secret" not in json.dumps(f), x
    gmux("stop"); put("args", ""); gmux("ls"); wait(lambda: args(), "not started again")
    assert args()[-4:] == ["-s", "read-only", "-m", "x1"], args()
    gmux("kill", s)
    print("ok  the others keep their options too")


def changes():
    """What Show Changes shows, which leaves the repository as it was."""
    d = DIR + "/repo"; os.makedirs(d + "/sub")
    def git(*a): return subprocess.run(["git", "-c", "user.name=a", "-c", "user.email=a@b", *a], cwd=d, capture_output=True, text=True, check=True).stdout
    def shown(): return subprocess.run(["/bin/bash", os.path.dirname(os.path.abspath(__file__)) + "/../shell/changes.sh"], cwd=d + "/sub", capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=20).stdout.replace("\033[m", "").replace("\033[32m", "")
    def write(f, t): open(f"{d}/{f}", "w").write(t)
    git("init", "-q"); write("first file", "one\n"); write("sub/staged", "two\n"); git("add", "sub/staged")
    t = shown(); assert "+one" in t and "+two" in t and "fatal" not in t, t
    git("add", "-A"); git("commit", "-qm", "x"); write("first file", "changed\n"); write("new", "fresh\n"); write("big", "zz\n" * 100_000); os.symlink("/etc/hosts", d + "/link"); write(".gitignore", "secret\n"); write("secret", "hush\n")
    before = git("status", "--porcelain"); t = shown()
    assert "changed" in t and "fresh" in t and "zz" not in t and "new and large: big" in t and "hush" not in t and "localhost" not in t, t[:2000]
    assert git("status", "--porcelain") == before
    print("ok  changes with new files, and before the first commit")


ALL = [replies, marks, back, forks, tasks, options, changes]
def home():
    os.makedirs(HOME + "/bin"); os.makedirs(HOME + "/.config/fish")
    for a in ("claude", "codex"):
        put("agent", AGENT); put("bin/" + a, f'#!/bin/bash\nexec -a {a} /bin/bash "$HOME/agent" "$@"\n'); os.chmod(f"{HOME}/bin/{a}", 0o755)
    for f in (".bash_profile", ".zprofile"): put(f, f'export PATH="{HOME}/bin:$PATH"\n')
    put(".config/fish/config.fish", f"set -gx PATH {HOME}/bin $PATH\n")


if __name__ == "__main__":
    home()
    try:
        for t in ALL:
            if len(sys.argv) < 2 or t.__name__ in sys.argv[1:]: t()
    finally:
        subprocess.run([BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
