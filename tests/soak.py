#!/usr/bin/env python3
"""Looks for leaks: the same abuse in rounds, and what the service holds after
each. It may grow at first, but has to level off.

    soak.py [kind ...]      all kinds, each with a service of its own
"""
import json, os, shutil, signal, socket, struct, subprocess, sys, tempfile, time

BIN = os.environ.get("GMUX_BIN") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "../target/release/gmux")
SIZE = {"cols": 120, "rows": 40, "width": 0, "height": 0}
ROUNDS, SECS = int(os.environ.get("ROUNDS", 8)), float(os.environ.get("SECS", 5))


class Link:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.settimeout(15)
        self.s.connect(path)

    def put(self, kind, body):
        self.s.sendall(struct.pack("<BI", kind, len(body)) + body)

    def exactly(self, n):
        b = bytearray()
        while len(b) < n:
            x = self.s.recv(min(n - len(b), 1 << 20))
            if not x: raise EOFError
            b += x
        return bytes(b)

    def frame(self):
        kind, n = struct.unpack("<BI", self.exactly(5))
        return kind, self.exactly(n)

    def ask(self, do, **a):
        self.put(1, json.dumps({"do": do, **a}).encode())
        r = json.loads(self.frame()[1])
        if r.get("error"): raise RuntimeError(r["error"])
        return r


class Soak:
    def __init__(self, kind):
        self.kind, self.dir = kind, tempfile.mkdtemp(prefix="gmux-soak-", dir="/tmp")
        self.path = self.dir + "/s.sock"
        self.env = {**os.environ, "GMUX_SOCKET": self.path}
        subprocess.run([BIN, "ls"], env=self.env, check=True, capture_output=True)
        self.link = Link(self.path)
        self.pid = self.link.s.getsockopt(0, 2)      # LOCAL_PEERPID
        self.held = []

    def new(self, name, *cmd):
        return str(self.link.ask("new", name=name, command=list(cmd), cwd="/tmp", env={}, size=SIZE)["id"])

    def attach(self, id):
        l = Link(self.path)
        l.put(1, json.dumps({"do": "attach", "session": id, "size": SIZE}).encode())
        return l

    def until(self):
        end = time.time() + SECS
        n = 0
        while time.time() < end:
            yield n
            n += 1
        self.n = n

    # Every kind gives: prepare, one round.
    def sessions(self):
        """Sessions come and go."""
        def go():
            for i in self.until():
                a = self.new("x", "/bin/sh", "-c", "echo hello; exec sleep 99")
                self.link.ask("kill", sessions=[a])
        return go

    def windows(self):
        """Windows come and go, most of them without a word."""
        a = self.new("w", "/bin/bash", "-c", "seq 1 20000; exec sleep 9999")
        time.sleep(1)
        def go():
            for i in self.until():
                l = self.attach(a)
                if i % 2: l.frame()
                l.s.close()
        return go

    def output(self):
        """Everything a program can print, much of it broken."""
        a = self.new("o", "/usr/bin/python3", "-c", r"""
import os, random, base64
r = random.Random(1)
def w(b):
    while b: b = b[os.write(1, b):]
while 1:
    b = bytearray()
    for i in range(400):
        k = r.randrange(12)
        if k < 4: b += b"\x1b[38;2;%d;%d;%dm" % (r.randrange(256), r.randrange(256), r.randrange(256)) + bytes(r.randrange(32, 127) for _ in range(r.randrange(200))) + b"\r\n"
        elif k == 4: b += "".join(chr(r.randrange(0x4e00, 0x9fff)) for _ in range(60)).encode() + b"\n"
        elif k == 5: b += b"\x1b]8;id=%d;http://x/%d\x07link\x1b]8;;\x07" % (r.randrange(10**9), r.randrange(10**9))
        elif k == 6: b += b"\x1b]2;title %d\x07" % r.randrange(10**9)
        elif k == 7: b += b"\x1b[?1049h" + b"x" * 500 + b"\x1b[?1049l"
        elif k == 8: b += b"\x1b_Ga=T,f=24,s=20,v=20,i=%d;" % r.randrange(1, 10**6) + base64.b64encode(os.urandom(1200)) + b"\x1b\\"
        elif k == 9: b += "e\u0301\u0302\u0303\u0304".encode() * 40
        elif k == 10: b += os.urandom(100)
        else: b += b"\x1b]7501;state=working:msg=%s\x07" % base64.b64encode(b"%d" % r.randrange(10**9))
    b += b"\x1b\\\x18\x1b[0m\x1b[?1049l"
    w(bytes(b))
""")
        def go(): time.sleep(SECS); self.n = 1
        return go

    def endless(self):
        """One control sequence that never ends."""
        for i, start in enumerate(("\\033]2;", "\\033]52;c;", "\\033_Ga=T,f=24,s=9999,v=9999;", "\\033P+q", "\\033]7501;msg=")):
            self.new(f"e{i}", "/bin/sh", "-c", f"printf '{start}'; exec yes AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA | tr -d '\\n'")
        def go(): time.sleep(SECS); self.n = 1
        return go

    def stuck(self):
        """Windows and watchers that stop reading, programs that never read."""
        a = self.new("s", "/bin/sh", "-c", "exec yes 0123456789012345678901234567890123456789")
        b = self.new("deaf", "/bin/sh", "-c", "stty raw; exec sleep 9999")
        for _ in range(4):
            l = Link(self.path); l.put(1, b'{"do":"watch"}'); self.held.append(l)
        self.held.append(self.attach(a))
        d = self.attach(b); self.held.append(d); d.s.settimeout(0.2)
        def go():
            for i in self.until():
                try: d.put(2, b"x" * 60000)
                except OSError: pass
                self.link.ask("rename", session=a, name=f"s{i}")
                self.link.ask("list")
                time.sleep(0.005)
        return go

    def deaf(self):
        """Pastes into programs that never read, then both go."""
        def go():
            for i in self.until():
                a = self.new("d", "/bin/sh", "-c", "stty raw; exec sleep 99")
                l = self.attach(a); l.s.settimeout(0.05); time.sleep(0.05)
                try: l.put(2, b"x" * 200000)
                except OSError: pass
                if i % 2: l.s.close()
                self.link.ask("kill", sessions=[a])
                l.s.close()
        return go

    def layout(self):
        """The window hears of a change after every little thing."""
        ids = [self.new(f"l{i}", "/bin/sh", "-c", "exec sleep 9999") for i in range(6)]
        def go():
            for i in self.until():
                w = Link(self.path); w.put(1, b'{"do":"watch"}'); w.frame()
                self.link.ask("rename", session=ids[i % 6], name=f"n{i}")
                s = self.link.ask("edit", edit={"op": "add_space", "name": f"sp{i}"})["id"]
                self.link.ask("edit", edit={"op": "delete_space", "id": s})
                self.link.ask("text", session=ids[0])
                w.s.close()
        return go

    def look(self):
        mb = json.loads(subprocess.run([BIN, "status"], env=self.env, capture_output=True, text=True, timeout=20).stdout)["bytes"] / 2**20
        # The keeper holds each terminal once more; its memory is in there already.
        k = subprocess.run(["lsof", "-t", self.path.replace(".sock", ".keep.sock")], capture_output=True, text=True).stdout.split()[:1]
        kfiles = len(subprocess.run(["lsof", "-n", "-P", "-p", k[0]], capture_output=True, text=True).stdout.splitlines()) if k else 0
        files = len(subprocess.run(["lsof", "-n", "-P", "-p", str(self.pid)], capture_output=True, text=True).stdout.splitlines())
        threads = len(subprocess.run(["ps", "-M", "-p", str(self.pid)], capture_output=True, text=True).stdout.splitlines()) - 1
        files += kfiles
        kids = len(subprocess.run(["pgrep", "-P", k[0] if k else str(self.pid)], capture_output=True, text=True).stdout.split())
        return round(mb, 1), files, threads, kids

    def run(self):
        try:
            go = getattr(self, self.kind)()
            seen, done = [self.look()], 0
            for _ in range(ROUNDS):
                go()
                done += self.n
                time.sleep(0.4)
                seen.append(self.look())
            mb, files, threads, kids = zip(*seen)
            time.sleep(5)
            rest = self.look()
            half = len(mb) // 2
            # A leak lifts the low points too; what comes and goes does not.
            low = lambda x: min(x[half + 1:]) - max(x[1:half + 1])
            grows = low(mb) > max(0.5, 0.03 * mb[half]) or files[-1] > files[half] + 3 or threads[-1] > threads[half] + max(25, threads[half] // 2) or kids[-1] > kids[half] + 1 or rest[2] > threads[0] + 6
            print(f"{'GROWS' if grows else 'ok   '} {self.kind:<9} {done:>6} rounds  MB {' '.join(map(str, mb))} | files {files[0]}→{files[half]}→{files[-1]} threads {threads[0]}→{threads[half]}→{threads[-1]} children {kids[0]}→{kids[-1]} | at rest: {rest[0]} MB, {rest[1]} files, {rest[2]} threads, {rest[3]} children", flush=True)
            return not grows
        except Exception as e:
            print(f"BAD   {self.kind}: {type(e).__name__} {e}", flush=True)
            return False
        finally:
            if os.environ.get("LEAKS"): print(subprocess.run(["leaks", str(self.pid)], capture_output=True, text=True).stdout[-1500:])
            self.quit()

    def quit(self):
        for l in self.held: l.s.close()
        try: os.kill(self.pid, signal.SIGTERM)
        except ProcessLookupError: print("BAD   the service is gone")
        for _ in range(100):
            try: os.kill(self.pid, 0)
            except ProcessLookupError: break
            time.sleep(0.05)
        else:
            print(f"BAD   {self.kind}: does not end")
            os.kill(self.pid, signal.SIGKILL)
        shutil.rmtree(self.dir, ignore_errors=True)


if __name__ == "__main__":
    kinds = sys.argv[1:] or ["sessions", "windows", "output", "endless", "stuck", "deaf", "layout"]
    kids = []
    for k in kinds:
        p = os.fork()
        if p == 0: os._exit(0 if Soak(k).run() else 1)
        kids.append(p)
    sys.exit(max(os.waitstatus_to_exitcode(os.waitpid(p, 0)[1]) for p in kids))
