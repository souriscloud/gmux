#!/usr/bin/env python3
"""Questions of agents, read and answered from outside: tests/ask.py [gmux.app]
The agent is made up; what it shows is what Claude and Codex really show."""
import json, os, shutil, subprocess, sys, time
import e2e
if len(sys.argv) > 1: e2e.BIN = os.path.abspath(sys.argv[1]) + "/Contents/MacOS/gmux"
from e2e import DIR, ENV, wait
BIN, HERE = e2e.BIN, os.path.dirname(os.path.abspath(__file__)) + "/../crates/gmux/tests/asks/"

# Shows a prompt, notes every byte that comes, and after the first shows what is next.
AGENT = r"""
stty raw -echo; cd "$1"
show() { printf '\033[2J\033[H'; sed 's/$/\r/' "$2$1.txt" | tr -d '\n' | sed 's/\r/\r\n/g' | perl -pe 'BEGIN{$/=undef} s/(\r\n)+$//'; printf '\033]7501;state=blocked:kind=%s\007' "$(cat kind)"; }
show "$(cat now)" "$2"
while IFS= read -r -n1 -d '' c; do
  printf %s "$c" >>log
  if [ -f next ]; then mv next now; sleep .1; show "$(cat now)" "$2"; elif [ ! -f over ]; then touch over; printf '\033[2J\033[H> \033]7501;state=idle\007'; fi
done
"""


def run(*a, stdin="", env=ENV):
    r = subprocess.run([BIN, *a], env=env, capture_output=True, text=True, input=stdin, timeout=30)
    return r.returncode, r.stdout.strip(), r.stderr.strip()
def gmux(*a, **k):
    code, out, err = run(*a, **k)
    assert code == 0, (a, code, err)
    return out


class Agent:
    def __init__(self, name, shows, kind="permission", who="claude", next=None):
        self.name, self.d = name, f"{DIR}/{name}"
        os.mkdir(self.d)
        for f, t in [("now", shows), ("kind", kind), ("next", next), ("agent.sh", AGENT)]:
            if t: open(f"{self.d}/{f}", "w").write(t)
        # As wide as the samples; what is out of sight in them stays so.
        rows = len(open(HERE + shows + ".txt").read().rstrip("\n").split("\n"))
        gmux("new", "-n", name, "-C", "/tmp", "--size", f"80x{max(rows, 30)}", "--", "/bin/bash", "-c", f'(exec -a {who} /bin/bash {self.d}/agent.sh {self.d} {HERE})')
        wait(lambda: json.loads(gmux("get", name))["state"] in ("approval", "question") and "1." in gmux("screen", name), "it does not ask")
        time.sleep(0.2)
    def ask(self): return json.loads(gmux("ask", self.name))
    def log(self): return open(self.d + "/log").read() if os.path.exists(self.d + "/log") else ""
    def answer(self, id, n, *words): return run("answer", self.name, id, str(n), *words)


def plain():
    a = Agent("yes", "claude-command"); q = a.ask()
    assert q["kind"] == "command" and q["what"] == "curl -sI https://example.com | head -1" and len(q["choices"]) == 4, q
    code, _, err = a.answer("0" * 16, 1)
    assert code == 1 and "something else" in err and a.log() == "", err
    assert a.answer(q["id"], 9)[0] == 1 and a.log() == ""
    assert a.answer(q["id"], 1) == (0, "", "") and a.log() == "1", a.log()
    # Answered: the same once more must not end up in its field.
    assert a.answer(q["id"], 1)[0] == 1 and a.log() == "1", a.log()
    c = Agent("codex", "codex-change", who="codex"); q = c.ask()
    assert q["kind"] == "change" and q["what"] == "+hello" and c.answer(q["id"], 1)[0] == 0 and c.log() == "1"
    for n, w in [("agy", "agy"), ("other", "vim")]:
        assert run("ask", Agent(n, "claude-command", who=w).name)[0] == 1
    assert run("ask", Agent("many", "claude-many", "question").name)[0] == 1
    print("ok  asked, answered once, and nothing guessed")


def words():
    a = Agent("no", "claude-change"); q = a.ask()
    assert a.answer(q["id"], 3, "use a", "constant\n\x1b[2J")[0] == 0
    wait(lambda: a.log().endswith("\n"), a.log)   # bash makes a newline of Enter
    assert a.log() == "3use a constant  [2J\n", repr(a.log())
    # It asks for the next thing at once: the words are not about that.
    b = Agent("next", "claude-change", next="claude-command"); q = b.ask()
    code, _, err = b.answer(q["id"], 3, "use a constant")
    assert code == 1 and "words were not sent" in err and b.log() == "3", (err, b.log())
    assert b.ask()["kind"] == "command"
    print("ok  words go where they are meant to, or nowhere")


def others():
    a = Agent("mine", "claude-command"); q = a.ask()
    gmux("new", "-n", "sh", "-C", "/tmp", "--", "/bin/bash", "--norc", "-i"); time.sleep(0.2)
    gmux("send", "sh", f"'{BIN}' answer mine {q['id']} 1; echo code-$?")
    wait(lambda: "code-1" in gmux("text", "sh"), gmux("text", "sh"))
    assert "for the person" in " ".join(gmux("text", "sh").split()) and a.log() == "", gmux("text", "sh")
    print("ok  another agent cannot answer")


def whole():
    a = Agent("long", "claude-write")
    assert run("ask", "long")[0] == 1, "half of it was taken for all"
    said = json.dumps({"tool_name": "Write", "tool_input": {"file_path": "/x/notes.md", "content": "one\ntwo"}})
    # From another session, it is not believed.
    gmux("new", "-n", "liar", "-C", "/tmp", "--", "/bin/bash", "--norc", "-i"); time.sleep(0.2)
    open(DIR + "/said", "w").write(said)
    n = gmux("get", "long", "id")
    gmux("send", "liar", f"GMUX_SESSION={n} '{BIN}' asks <{DIR}/said; echo done-$?")
    wait(lambda: "done-0" in gmux("text", "liar"), "no end")
    assert run("ask", "long")[0] == 1, "another session was believed"
    assert run("asks", stdin=said, env={**ENV, "GMUX_SESSION": n}) == (0, "", "")
    assert a.ask()["what"] == "+one\n+two"
    # Claude goes on by itself, whatever happens to it.
    for env, text in [({**ENV, "GMUX_SESSION": "999"}, said), (ENV, said), ({**ENV, "GMUX_SESSION": n}, "no json"), ({**ENV, "GMUX_SOCKET": DIR + "/none/s.sock", "GMUX_SESSION": n}, said)]:
        assert run("asks", stdin=text, env=env) == (0, "", ""), text
    print("ok  what is out of sight comes from Claude itself")


if __name__ == "__main__":
    try:
        plain(); words(); others(); whole()
    finally:
        subprocess.run([BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
