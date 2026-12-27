#!/usr/bin/env python3
"""Other machines and other users know this terminal: tests/ssh.py [gmux.app]
A real ssh server of its own on this Mac, that is told nothing but TERM."""
import getpass, json, os, shutil, socket, subprocess, sys, time
import e2e
if len(sys.argv) > 1: e2e.BIN = os.path.abspath(sys.argv[1]) + "/Contents/MacOS/gmux"
from e2e import DIR, ENV, wait
BIN = e2e.BIN
def gmux(*a, env=ENV):
    r = subprocess.run([BIN, *a], env=env, capture_output=True, text=True, timeout=30)
    assert r.returncode == 0, (a, r.stderr)
    return r.stdout.rstrip("\n")

D = DIR + "/ssh"; os.makedirs(D, 0o700)
for k in ("host", "key"): subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", f"{D}/{k}"], check=True)
shutil.copy(D + "/key.pub", D + "/may")
with socket.socket() as s: s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]
open(D + "/conf", "w").write(f"Port {port}\nListenAddress 127.0.0.1\nHostKey {D}/host\nAuthorizedKeysFile {D}/may\nStrictModes no\nUsePAM no\nPidFile none\nPasswordAuthentication no\n")
server = subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", D + "/conf"], stderr=open(D + "/log", "w"))
SSH = f"ssh -tt -F /dev/null -i {D}/key -p {port} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR {getpass.getuser()}@127.0.0.1"
try:
    # Whatever the one who asks for a session says of its own terminal.
    old = {**ENV, "TERM": "xterm-ghostty", "TERMINFO": "/nowhere", "TERM_PROGRAM": "Apple_Terminal"}
    gmux("new", "-n", "far", "-C", "/tmp", "--", "/bin/bash", "--norc", "-i", env=old)
    gmux("send", "far", "echo $TERM,$TERM_PROGRAM,$COLORTERM, $(tput colors) $(infocmp >/dev/null && echo known)")
    wait(lambda: "xterm-256color,ghostty,truecolor, 256 known" in gmux("text", "far"), lambda: gmux("text", "far"))
    if len(sys.argv) > 1:
        gmux("send", "far", "clear; infocmp -x | grep -c 'Tc,.*XT'; tput sitm | cat -v")
        wait(lambda: "1\n^[[3m" in gmux("screen", "far"), lambda: gmux("screen", "far"))
    print("ok  known here, with everything it can do")
    # Past our own `ssh`: with nothing but the name, and nothing put anywhere.
    gmux("send", "far", f"command {SSH} /bin/bash --norc -i")
    time.sleep(1); gmux("send", "far", "clear; echo far-$TERM-$TERMINFO-$((40+2)) $(tput colors)")
    wait(lambda: "far-xterm-256color--42 256" in gmux("screen", "far"), lambda: gmux("screen", "far") + open(D + "/log").read())
    assert gmux("screen", "far").splitlines()[0].startswith("far-"), "not cleared"
    gmux("send", "far", "less /etc/services"); wait(lambda: json.loads(gmux("screen", "far", "--json"))["alternate"], "less does not work")
    assert "not fully" not in gmux("screen", "far"); gmux("key", "far", "q")
    gmux("send", "far", "top -l 0 | head -1; vim -N -u NONE /etc/hosts"); wait(lambda: json.loads(gmux("screen", "far", "--json"))["alternate"], "no vim")
    gmux("key", "far", ":", "q", "enter"); assert gmux("get", "far", "running") == "ssh", gmux("get", "far")
    print("ok  works on another machine that knows nothing of it")
    gmux("send", "far", "exit")
    if len(sys.argv) > 1:
        # What `ssh` typed into a shell does. The other machine has a home of its
        # own for each, so nothing gets into the real one.
        more = []
        def over(name, mode=0o700):
            home = f"{D}/{name}"; os.makedirs(home); os.chmod(home, mode)
            with socket.socket() as s: s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]
            # A file, as the command itself goes through the shell of whoever runs this.
            open(f"{D}/force-{name}", "w").write(f'unset TERMINFO; export HOME={home}\nexec /bin/sh -c "${{SSH_ORIGINAL_COMMAND:-exec /bin/bash --norc -i}}"\n')
            force = f"ForceCommand /bin/sh {D}/force-{name}"
            open(f"{D}/conf-{name}", "w").write(open(D + "/conf").read().replace(f"Port {port}", f"Port {p}") + force + "\n")
            more.append(subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", f"{D}/conf-{name}"], stderr=open(D + "/log2", "a")))
            return SSH.replace(" -tt", "").replace(f"-p {port} ", f"-p {p} ").replace("/dev/null -o Log", D + "/known -o Log")
        def shows(n, t, all=False): wait(lambda: t in gmux("text" if all else "screen", n), lambda: gmux("text", n) + open(D + "/log2").read())
        try:
            shells = [s for s in ("/bin/zsh", "/bin/bash", "/opt/homebrew/bin/fish") if os.path.exists(s)]
            for sh in shells:
                n = os.path.basename(sh); there = over("home-" + n)
                gmux("new", "-n", n, "-C", "/tmp", env={**ENV, "SHELL": sh}); time.sleep(1.5)
                gmux("send", n, there); shows(n, "knows this terminal now", True)
                time.sleep(0.7); gmux("send", n, "clear; echo there-$TERM-$(infocmp >/dev/null && echo known)")
                shows(n, "there-xterm-ghostty-known"); assert gmux("get", n, "running") == "ssh"
                assert os.path.exists(f"{D}/home-{n}/.terminfo/78/xterm-ghostty")
                gmux("send", n, "exit 7"); time.sleep(0.6); gmux("send", n, "echo code=" + ("$status" if n == "fish" else "$?")); shows(n, "code=7")
                # From now on nothing but ssh; and what is no terminal is left alone.
                gmux("send", n, "clear; " + there); time.sleep(1.2); gmux("send", n, "echo again-$TERM"); shows(n, "again-xterm-ghostty")
                assert "knows" not in gmux("screen", n)
                gmux("send", n, "exit"); time.sleep(0.4); gmux("send", n, f"clear; {there} 'echo pi''pe' | tr a-z A-Z"); shows(n, "PIPE")
            shut = over("shut", 0o500)
            gmux("send", "zsh", "clear; " + shut); shows("zsh", "does not take", True)
            time.sleep(0.7); gmux("send", "zsh", "echo shut-$TERM"); shows("zsh", "shut-xterm-256color"); gmux("send", "zsh", "exit")
            gmux("option", "ssh", "off"); time.sleep(0.4); gmux("send", "zsh", "clear; " + there); time.sleep(1.2)
            gmux("send", "zsh", "echo off-$TERM"); shows("zsh", "off-xterm-256color")
            print("ok  brings the terminfo along from zsh, bash and fish, and does without where it has to")
        finally:
            for m in more: m.kill(); m.wait()
finally:
    server.kill(); server.wait(); subprocess.run([BIN, "stop"], env=ENV); shutil.rmtree(DIR, ignore_errors=True)
