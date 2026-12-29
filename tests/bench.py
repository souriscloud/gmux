#!/usr/bin/env python3
"""gmux next to other terminals, on a Mac nobody works on: windows open and close.
usage: bench.py <folder> [--rounds N] [--only a,b] [--many sessions] [--try]
<folder> has `apps` with the terminals and `zellij/zellij`; results go to <folder>/results.jsonl.
A terminal that runs already is left alone and left out. Only what was started here is ended, by number."""
import ctypes, json, os, shutil, signal, statistics, subprocess, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)) + "/bench"
F = os.path.abspath(sys.argv[1]); A = F + "/apps"
def arg(n, d): return sys.argv[sys.argv.index(n) + 1] if n in sys.argv else d
TRY = "--try" in sys.argv
COLS, ROWS, IDLE = 120, 36, 2 if TRY else 20
libc = ctypes.CDLL(None)


def path(pid):
    b = ctypes.create_string_buffer(4096)
    return b.value.decode() if libc.proc_pidpath(pid, b, 4096) > 0 else ""


def running(folder):
    out = subprocess.run(["ps", "-axo", "pid="], capture_output=True, text=True).stdout.split()
    return {int(p) for p in out if path(int(p)).startswith(folder)}


def cost(pids):
    """Memory in MB as Activity Monitor counts it, processor time in ms, wakeups."""
    class Base(ctypes.Structure): _fields_ = [("n", ctypes.c_uint32), ("d", ctypes.c_uint32)]
    b = Base(); libc.mach_timebase_info(ctypes.byref(b))
    mb = ms = wakes = 0
    for p in pids:
        u = (ctypes.c_uint64 * 64)()
        if libc.proc_pid_rusage(p, 4, u): continue
        # After the 16 bytes of a uuid: user, system, idle wakeups, …, footprint is the eighth.
        v = u[2:]
        mb += v[7] / 1e6; ms += (v[0] + v[1]) * b.n / b.d / 1e6; wakes += v[2]
    return mb, ms, wakes


def opened(app, *args, env=()):
    subprocess.run(["open", "-n", "-a", app, *[x for e in env for x in ("--env", e)], *(["--args", *args] if args else [])], check=True)


# Each starts one window with this script in it, 120x36 where that can be told, 10,000 lines or more.
def ghostty(d, run): opened(APPS["ghostty"], "--config-default-files=false", "--window-save-state=never", "--confirm-close-surface=false", f"--window-width={COLS}", f"--window-height={ROWS}", "--command=" + run)
def kitty(d, run): opened(APPS["kitty"], "--config", "NONE", "-o", "remember_window_size=no", "-o", f"initial_window_width={COLS}c", "-o", f"initial_window_height={ROWS}c", "-o", "scrollback_lines=10000", "-o", "allow_remote_control=yes", "--listen-on", f"unix:{d}/k", run)
def wezterm(d, run): opened(APPS["wezterm"], "-n", "--config", f"initial_cols={COLS}", "--config", f"initial_rows={ROWS}", "--config", "scrollback_lines=10000", "start", "--", run)
def alacritty(d, run): opened(APPS["alacritty"], "--socket", d + "/a", "-o", "scrolling.history=10000", "-o", f"window.dimensions.columns={COLS}", "-o", f"window.dimensions.lines={ROWS}", "-e", run)
def terminal(d, run): subprocess.run(["open", "-a", APPS["terminal"], run], check=True)
def iterm(d, run):
    # It asks before it runs a command from outside, but not one of a profile.
    os.makedirs(os.path.dirname(PROFILE), exist_ok=True)
    with open(PROFILE, "w") as f: json.dump({"Profiles": [{"Name": "bench", "Guid": "gmux-bench", "Custom Command": "Yes", "Command": run, "Scrollback Lines": 10000, "Columns": COLS, "Rows": ROWS}]}, f)
    opened(APPS["iterm"], "-Default Bookmark Guid", "gmux-bench")
def gmux(d, run):
    opened(APPS["gmux"], env=[f"GMUX_SOCKET={d}/s.sock"])
    tool, env = APPS["gmux"] + "/Contents/MacOS/gmux", {**os.environ, "GMUX_SOCKET": d + "/s.sock"}
    for _ in range(100):
        if os.path.exists(d + "/s.app.sock"): break
        time.sleep(.1)
    # A session is there already, or it would not be a first start.
    subprocess.run([tool, "new", "-n", "bench", "--", run], env=env, check=True, capture_output=True)
    subprocess.run([tool, "app", "select", "bench"], env=env, capture_output=True)
def ghostty_zellij(d, run):
    with open(d + "/z.kdl", "w") as f: f.write(f'default_shell "{run}"\nscroll_buffer_size 10000\nshow_startup_tips false\nshow_release_notes false\n')
    with open(d + "/z.command", "w") as f: f.write(f'#!/bin/sh\nexport ZELLIJ_SOCKET_DIR={d}/z\nexec {F}/zellij/zellij --config {d}/z.kdl --data-dir {d}/zd --session bench\n')
    os.chmod(d + "/z.command", 0o755)
    ghostty(d, d + "/z.command")


def again(*a, **env): subprocess.run(a, env={**os.environ, **env}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
# One session more in the same terminal, where it can be told that from outside.
MORE = {
    # Shown once too, as a new tab of the others is.
    "gmux": lambda d, run: again("/bin/sh", "-c", '"$0" app select $("$0" new -- "$1"); sleep .5', APPS["gmux"] + "/Contents/MacOS/gmux", run, GMUX_SOCKET=d + "/s.sock"),
    "kitty": lambda d, run: again(APPS["kitty"] + "/Contents/MacOS/kitten", "@", "--to", f"unix:{d}/k", "launch", "--type=tab", run),
    "wezterm": lambda d, run: again(APPS["wezterm"] + "/Contents/MacOS/wezterm", "cli", "--no-auto-start", "spawn", "--", run, WEZTERM_UNIX_SOCKET=os.path.expanduser(f"~/.local/share/wezterm/gui-sock-{max(running(APPS['wezterm']))}")),
    "alacritty": lambda d, run: again(APPS["alacritty"] + "/Contents/MacOS/alacritty", "msg", "--socket", d + "/a", "create-window", "-e", run),
    "terminal": lambda d, run: again("open", "-a", APPS["terminal"], run),
    "ghostty+zellij": lambda d, run: again(F + "/zellij/zellij", "--session", "bench", "action", "new-tab", ZELLIJ_SOCKET_DIR=d + "/z"),
}
PROFILE = os.path.expanduser("~/Library/Application Support/iTerm2/DynamicProfiles/gmux-bench.json")
APPS = {"ghostty": "/Applications/Ghostty.app", "kitty": A + "/kitty.app", "wezterm": A + "/WezTerm.app", "alacritty": A + "/Alacritty.app",
        "terminal": "/System/Applications/Utilities/Terminal.app", "iterm": A + "/iTerm.app", "gmux": A + "/gmux.app"}
WAYS = {"gmux": (gmux, ["gmux"]), "ghostty": (ghostty, ["ghostty"]), "terminal": (terminal, ["terminal"]), "iterm": (iterm, ["iterm"]), "kitty": (kitty, ["kitty"]),
        "wezterm": (wezterm, ["wezterm"]), "alacritty": (alacritty, ["alacritty"]), "ghostty+zellij": (ghostty_zellij, ["ghostty", F + "/zellij/"])}


def one(name, many=1):
    start, of = WAYS[name]
    folders = [APPS.get(o, o) for o in of]
    if any(running(f) for f in folders): return {"name": name, "skipped": "it runs already"}
    # Short, for the sockets in it.
    d = f"{F}/r"; shutil.rmtree(d, ignore_errors=True); os.mkdir(d)
    run = d + "/probe.command"
    with open(run, "w") as f: f.write(f"#!/bin/sh\nexec /usr/bin/python3 {HERE}/inside.py {d} {'' if TRY or many > 1 else 'measure'}\n")
    os.chmod(run, 0o755)
    w = subprocess.Popen([F + "/window", folders[0] + "/"], stdout=subprocess.PIPE, text=True); time.sleep(.3)
    r, mine = {"name": name, "at": time.time()}, set()
    def there(): return [f for f in os.listdir(d) if f.endswith(".result")]
    try:
        t = time.time(); start(d, run)
        end = time.time() + (20 if TRY else 180)
        while time.time() < end and not there(): time.sleep(.2)
        got = there()
        for i in range(2, many + 1):
            MORE[name](d, run)
            until = time.time() + 15
            while len(there()) < i and time.time() < until: time.sleep(.1)
        r["sessions"] = len(there())
        try: seen = w.communicate(timeout=5)[0].split()
        except subprocess.TimeoutExpired: seen = []
        if seen: r["window_ms"], r["window"] = (float(seen[0]) - t) * 1000, seen[1:]
        if got:
            with open(f"{d}/{got[0]}") as f: r.update(json.load(f))
            r["ready_ms"] = (r.pop("ready") - t) * 1000
        time.sleep(1 if TRY else 8)
        mine = set().union(*map(running, folders))
        a = cost(mine); t = time.time(); time.sleep(IDLE); b = cost(mine); t = time.time() - t
        r.update(mb=b[0], idle_cpu=(b[1] - a[1]) / t / 10, idle_wakes=(b[2] - a[2]) / t, processes=len(mine))
    finally:
        w.kill()
        open(d + "/stop", "w").close(); time.sleep(1.5)
        for s in signal.SIGTERM, signal.SIGKILL:
            for p in set().union(mine, *map(running, folders)):
                # Nothing of this ran before, and it still is what it was.
                if any(path(p).startswith(f) for f in folders):
                    try: os.kill(p, s)
                    except ProcessLookupError: pass
            time.sleep(1)
        shutil.rmtree(d, ignore_errors=True)
        if os.path.exists(PROFILE): os.remove(PROFILE)
    return r


def texts():
    say = {"plain": "{i} the quick brown fox jumps over the lazy dog, again and again and again\r\n", "colour": "\x1b[3{c}m{i} the quick\x1b[1;4{c}m brown fox\x1b[0m jumps \x1b[38;5;{i8}mover the lazy\x1b[0m dog\r\n",
           "unicode": "{i} žluťoučký kůň 日本語のテキスト 한국어 🦊🚀 ─│┌┐ příliš ďábelské ódy\r\n"}
    for k, s in say.items():
        if os.path.exists(f"{F}/{k}"): continue
        with open(f"{F}/{k}", "w") as o:
            n = i = 0
            while n < 40e6: l = s.format(i=i, c=i % 8, i8=i % 256); n += len(l.encode()); i += 1; o.write(l)


if __name__ == "__main__":
    if not os.path.exists(F + "/window"): subprocess.run(["swiftc", "-O", HERE + "/window.swift", "-o", F + "/window"], check=True)
    texts()
    many = int(arg("--many", "1"))
    names = arg("--only", ",".join(MORE if many > 1 else WAYS)).split(",")
    awake = subprocess.Popen(["caffeinate", "-dim"])
    try:
        for n in range(int(arg("--rounds", "1"))):
            for name in names[n % len(names):] + names[:n % len(names)]:
                r = one(name, many)
                print(json.dumps(r), flush=True)
                if not TRY:
                    with open(F + "/results.jsonl", "a") as f: f.write(json.dumps(r) + "\n")
    finally: awake.terminate()
