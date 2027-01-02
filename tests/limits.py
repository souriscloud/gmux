#!/usr/bin/env python3
"""Usage limits, the list of everything, and who asks 1Password:
tests/limits.py [names]. With the made-up agents of reply.py."""
import base64, json, os, shutil, subprocess, sys, time
import reply
from reply import BIN, DIR, ENV, HOME, ID, get, gmux, put, read, run, start, wait

ENV.update(GMUX_STATS_EVERY="1", GMUX_GRACE="1")
HIT = '{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"id":"x","content":[{"type":"text","text":"You have hit your limit"}]}}\n'


def meter(s, used, resets):
    line = {"rate_limits": {"five_hour": {"used_percentage": used, "resets_at": resets}, "seven_day": {"used_percentage": 40, "resets_at": resets + 90000}}}
    subprocess.run([BIN, "meter"], env={**ENV, "GMUX_SESSION": s}, input=json.dumps(line), text=True, check=True, capture_output=True)


def screen(s, n, text, sign="❯", field=""):
    """It works for a moment, and then that is all it shows."""
    put("block." + ID % n, r"\033]7501;state=working\007"); gmux("send", s, "--no-enter", "x"); time.sleep(0.5)
    put("block." + ID % n, r"\033[2J\033[H" + text.replace("\n", r"\r\n") + rf"\r\n\r\n────────\r\n{sign} {field}\r\n────────\r\n\033]7501;state=done\007"); gmux("send", s, "--no-enter", "x")


def hit(s, n, text, resets):
    meter(s, 100, resets); open(f"{HOME}/.claude/projects/p/{ID % n}.jsonl", "a").write(HIT); screen(s, n, text); put("log." + ID % n, "")
    wait(lambda: get(s)["limited"] == resets, lambda: f"no limit: {get(s)}")


def claude():
    """Claude goes on by itself, so it is left alone, and never restarted meanwhile."""
    v = HOME + "/.local/share/claude/versions"; os.makedirs(v); open(v + "/2.0.0", "w").write(""); os.utime(v + "/2.0.0", (1, 1)); os.makedirs(HOME + "/.local/bin"); os.symlink(v + "/2.0.0", HOME + "/.local/bin/claude")
    gmux("option", "after_limit", "on"); gmux("option", "fresh", "off")
    s = start("api", "It is all done and pushed.", 1); hit(s, 1, "⏺ Half of it\n\nUsage limit reached · limit resets 3:45pm\n  Continuing automatically at 3:45pm · esc to cancel", int(time.time()) + 3)
    time.sleep(3.2)
    out = gmux("refresh"); assert "waits for its usage limit" in out, out
    time.sleep(3); assert read("log." + ID % 1) == "", read("log." + ID % 1)
    # The line has gone, the limit has not.
    screen(s, 1, "⏺ Half of it"); put("log." + ID % 1, ""); wait(lambda: get(s)["limited"] > 0, "no limit"); time.sleep(3.2)
    out = gmux("refresh"); assert "waits for its usage limit" in out, out
    # Another service takes over, and still knows.
    t = int(time.time()) + 900; hit(s, 1, "⏺ Half of it\n\nUsage limit reached · limit resets 3:45pm\n  Continuing automatically at 3:45pm · esc to cancel", t)
    gmux("restart"); wait(lambda: get(s)["limited"] == t, lambda: f"forgotten: {get(s)}")
    # Called off by the person.
    hit(s, 1, "Your usage limit has reset\n  Automatic continue cancelled · /rate-limit-options to wait again", int(time.time()) - 5)
    time.sleep(3); assert read("log." + ID % 1) == ""
    # The Mac slept, and it waits for somebody.
    hit(s, 1, "Your usage limit has reset\n  Press ⏎ to continue", int(time.time()) + 2)
    assert read("log." + ID % 1) == ""
    wait(lambda: "continue where you left off" in read("log." + ID % 1), "it was not told to go on"); time.sleep(3)
    assert read("log." + ID % 1).count("usage limit") == 1
    gmux("kill", s); print("ok  Claude waits for its limit in peace, and goes on after sleep")


def codex():
    """Codex is told to go on, if that is wanted, once, and not over what stands there."""
    says = "• Half of it\n\n■ You have just hit your usage limit. Try again at 3:45 PM."
    s = start("web", "It is all done.", 2, agent="codex"); log = "log." + ID % 2
    def stop(after, field=""):
        # Its numbers come from its own file, which the made-up one does not have.
        meter_codex(s, int(time.time()) + after); screen(s, 2, says, "›", field); put(log, ""); wait(lambda: get(s)["limited"] > 1, lambda: f"no limit: {get(s)}")
    gmux("option", "after_limit", "off"); stop(1); time.sleep(4); assert read(log) == "", read(log)
    gmux("option", "after_limit", "on"); wait(lambda: read(log).count("where you left off") == 1, "not told"); time.sleep(3); assert read(log).count("where you left off") == 1
    stop(1, "half a thought"); time.sleep(4); assert read(log) == "", read(log)
    gmux("kill", s); print("ok  Codex goes on after its limit, when it may")


def meter_codex(s, resets):
    d = HOME + "/.codex/sessions/2027/01/02"; os.makedirs(d, exist_ok=True); f = f"{d}/rollout-2027-01-02T10-00-00-{ID % 2}.jsonl"
    if not os.path.exists(f): open(f, "w").write(json.dumps({"type": "session_meta", "payload": {"cwd": get(s)["cwd"]}}, separators=(",", ":")) + "\n")
    open(f, "a").write(json.dumps({"type": "event_msg", "payload": {"type": "token_count", "rate_limits": {"primary": {"used_percent": 100.0, "window_minutes": 300, "resets_at": resets}}}}, separators=(",", ":")) + "\n")


def tab(s): return next(t["id"] for p in json.loads(gmux("spaces", "--json"))["spaces"] for i in p["items"] for t in (i["tabs"] if i["group"] else [i]) if t["root"]["session"] == int(s))


def ask(what): return "\\033]7501;state=blocked:kind=permission:msg=" + base64.b64encode(what.encode()).decode() + "\\007" + what


def overview():
    a = start("api", "It is all done and pushed.", 3); b = start("ui", r"I changed the cart.\n\nShall I **push** it to the main branch?", 4); c = start("secret", "The plan for the party is ready.", 5)
    gmux("edit", json.dumps({"op": "set", "id": tab(c), "private": True}))
    wait(lambda: get(b)["asks"], "no question")
    out = gmux("overview"); all = {x["name"]: x for x in json.loads(out)}
    assert all["api"]["text"] == "It is all done and pushed." and all["ui"]["text"] == "Shall I push it to the main branch?" and all["ui"]["asks"], all
    assert "secret" not in all and "party" not in out, out
    gmux("kill", a, b, c); print("ok  a list of everything, without what is private")


def unlock():
    """`op` below an agent at work, started by a script of it."""
    s = start("ship", "It is all done.", 6); f = f"{HOME}/.claude/projects/p/{ID % 6}.jsonl"
    open(f, "a").write('{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"x","description":"Deploy the release build"}}]}}\n')
    put("block." + ID % 6, r"\033]7501;state=working\007")
    gmux("send", s, "--no-enter", "x"); wait(lambda: get(s)["state"] == "working", "does not work")
    assert get(s)["unlock"] == ""
    put("run." + ID % 6, "bash $HOME/deploy.sh"); gmux("send", s, "--no-enter", "x")
    wait(lambda: get(s)["purpose"], "nobody saw it", 5)
    i = get(s); assert (i["unlock"], i["purpose"]) == ("deploy.sh → op read op://Team/Api/key", "Deploy the release build"), i
    wait(lambda: get(s)["unlock"] == "", "it is over", 8)
    # One that has been open for long asks nobody, and a new one only if there is no `op`.
    os.symlink(HOME + "/bin/op", HOME + "/bin/op-ssh-sign"); put("run." + ID % 6, "$HOME/bin/op-ssh-sign -Y sign & sleep 2; kill $!"); gmux("send", s, "--no-enter", "x")
    wait(lambda: get(s)["unlock"] == "signing a commit", lambda: get(s)["unlock"], 5); wait(lambda: get(s)["unlock"] == "", "it is over", 8)
    gmux("option", "unlock", "off"); put("run." + ID % 6, "bash $HOME/deploy.sh"); gmux("send", s, "--no-enter", "x"); time.sleep(2); assert get(s)["unlock"] == ""
    gmux("kill", s); print("ok  who asks 1Password, and what for")


def home():
    """The agents of reply.py, which can also start something; and an `op` that only waits."""
    reply.AGENT = reply.AGENT.replace("; done\n", '\n  [ -f "$HOME/run.$id" ] && { t=$(cat "$HOME/run.$id"); rm "$HOME/run.$id"; eval "$t" </dev/null >/dev/null 2>&1 &  }; done\n')
    reply.home()
    # No copy of a program of macOS: that one is refused under another name.
    put("op.c", "#include <unistd.h>\nint main(){sleep(60);}"); subprocess.run(["cc", HOME + "/op.c", "-o", HOME + "/bin/op"], check=True)
    put("deploy.sh", 'op read op://Team/Api/key password=hunter2 & sleep ${1:-4}; kill $!; wait\n')


if __name__ == "__main__":
    home()
    try:
        for t in (claude, codex, overview, unlock):
            if len(sys.argv) < 2 or t.__name__ in sys.argv[1:]: t()
    finally:
        subprocess.run([BIN, "kill", "--all"], env=ENV, capture_output=True); time.sleep(0.5)
        subprocess.run([BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
