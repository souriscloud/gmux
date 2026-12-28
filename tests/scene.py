#!/usr/bin/env python3
"""Fills an empty service with made-up agents, for the app's self-test and for
looking at it. They print whatever escape codes are sent to them.
Usage: GMUX_SOCKET=... tests/scene.py <gmux binary>"""
import json, os, subprocess, sys

BIN = sys.argv[1]
assert os.environ.get("GMUX_SOCKET"), "not on the real service"
FAKE = 'printf "\\033]2;$1\\007$2"; stty -echo -icanon; (exec -a "$0" /bin/bash -c \'while IFS= read -r l; do printf "$l"; done\')'


def gmux(*a, env={}, **k):
    r = subprocess.run([BIN, *a], capture_output=True, text=True, env={**os.environ, **env}, **k)
    assert r.returncode == 0, (a, r.stderr)
    return r.stdout.strip()


def edit(**e): return gmux("edit", json.dumps(e))
def shell(name, *place, folder="/tmp"): return gmux("new", "-n", name, *place, "-C", folder, "--", "/bin/bash", "--norc", "-i")


def fake(name, agent, title, state="", *place, context=None):
    esc = f"\\033]7501;state={state}\\007" if state else ""
    s = gmux("new", "-n", name, *place, "-C", "/tmp", "--", "/bin/bash", "--norc", "-i", "-c", FAKE, agent, title, esc)
    if context:
        line = {"model": {"display_name": "Opus"}, "context_window": {"used_percentage": context}, "workspace": {"project_dir": "/nonexistent"},
                "rate_limits": {"five_hour": {"used_percentage": 41, "resets_at": 4102444800}, "seven_day": {"used_percentage": 78, "resets_at": 4102444800}}}
        gmux("meter", input=json.dumps(line), env={"GMUX_SESSION": s, "CLAUDE_CONFIG_DIR": "/nonexistent"})
    return s


def tab(session):
    def has(n): return n and (n["session"] == int(session) or any(map(has, n["parts"])))
    w = subprocess.Popen([BIN, "watch"], stdout=subprocess.PIPE, text=True)
    layout = json.loads(w.stdout.readline())["layout"]
    w.kill()
    return next(t["id"] for s in layout["spaces"] for i in s["items"] for t in (i["tabs"] if i["group"] else [i]) if has(t["root"]))


def fill():
    client = edit(op="add_space", name="Client Work", icon="briefcase.fill", color="orange")
    lab = edit(op="add_space", name="Lab", icon="🧪", color="green")
    fake("gmux", "claude", "Fix the build", "working:msg=UnVubmluZyB0ZXN0cw==", context=63)
    api = fake("api", "codex", "Add rate limits")
    web = fake("web", "cursor-agent", "Polish the header", "working")
    orbit = fake("orbit", "agy", "Gaze focus")
    shell("notes")
    shop = fake("shop", "claude", "Checkout flow", "working", context=92)
    logs = shell("logs", "--split", shop, folder=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    fake("review", "codex", "Review the diff", "", "--split", logs, "--down")
    fake("invoices", "claude", "Export to PDF", "", "--space", client, context=12)
    fake("shader", "agy", "Water", "working", "--space", lab)
    edit(op="group", tabs=[tab(api), tab(web)], name="Backend", color="purple")
    edit(op="set", id=tab(orbit), color="teal")


if __name__ == "__main__": fill()
