#!/usr/bin/env python3
"""Runs inside a terminal and measures it from there: inside.py <folder> [measure]
How long the terminal takes to answer a question, alone and after a lot of
output, which counts everything on the way there and back. Then it leaves
10,000 lines and waits to be ended."""
import fcntl, json, os, re, select, struct, sys, termios, time, tty

D = sys.argv[1]
old = termios.tcgetattr(0)
tty.setraw(0)


def write(b):
    while b: b = b[os.write(1, b):]


def answer(most=120):
    """Where the cursor is; asked for with ESC [ 6 n."""
    got, end = b"", time.time() + most
    while not re.search(rb"\x1b\[\d+;\d+R", got):
        if not select.select([0], [], [], max(0, end - time.time()))[0]: return False
        got += os.read(0, 4096)
    return True


write(b"\x1b[6n")
r = {"answers": answer(), "ready": time.time()}
time.sleep(2)
rows, cols = struct.unpack("4H", fcntl.ioctl(1, termios.TIOCGWINSZ, b"\0" * 8))[:2]
r["size"] = [cols, rows]
if "measure" in sys.argv[2:]:
    t = []
    for _ in range(600):
        a = time.perf_counter(); write(b"x\x1b[6n"); answer(5); t.append((time.perf_counter() - a) * 1e6)
        write(b"\r"); time.sleep(0.003)
    t.sort()
    r["answer_us"], r["answer_p99_us"] = t[300], t[593]
    for kind in "plain", "colour", "unicode":
        b = open(f"{D}/../{kind}", "rb").read()
        a = time.perf_counter(); write(b); write(b"\x1b[0m\x1b[6n"); answer()
        r[kind + "_mb_s"] = len(b) / (time.perf_counter() - a) / 1e6
write(b"\x1b[0m\x1b[2J\x1b[H")
for i in range(10000): write(f"\x1b[3{i % 8}m{i:>6} the quick brown fox jumps over the lazy dog, and then once again\x1b[0m\r\n".encode())
write(b"\x1b[6n"); answer()
termios.tcsetattr(0, termios.TCSADRAIN, old)
f = f"{D}/{os.getpid()}"
with open(f + ".new", "w") as o: json.dump(r, o)
os.rename(f + ".new", f + ".result")
while not os.path.exists(D + "/stop"): time.sleep(1)
