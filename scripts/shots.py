#!/usr/bin/env python3
"""The pictures of README and website, from made-up sessions in a service and a
home folder of their own: scripts/shots.py [gmux.app]. Needs ImageMagick.
Writes docs/screenshots."""
import base64, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ROOT + "/build/gmux.app") + "/Contents/MacOS/"
OUT = ROOT + "/docs/screenshots/"
HOME = tempfile.mkdtemp(prefix="gmux-shots.", dir="/private/tmp")
for k in [k for k in os.environ if k.startswith(("GMUX", "CLAUDE", "GHOSTTY"))]: del os.environ[k]
os.environ.update(HOME=HOME, CFFIXED_USER_HOME=HOME, SHELL="/bin/zsh", GMUX_SOCKET=HOME + "/s.sock", PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin")
open(HOME + "/.zshrc", "w").write("PROMPT='%F{cyan}%1~%f %F{magenta}❯%f '\n")
sys.path.insert(0, ROOT + "/tests")
sys.argv[1:] = [APP + "gmux"]
import scene
from scene import edit, fake, gmux, tab

B, D, G, R, Y, C, M, _ = ("\033[%sm" % n for n in ("1", "38;5;245", "32", "31", "33", "36", "38;5;174", "0"))


def show(session, text, state=""):
    """As a program would write it."""
    if state: text += f"\033]7501;state={state}\007"
    raw = ("\033[2J\033[H" + text.strip("\n")).replace("\\", "\\\\").replace("%", "%%").replace("\033", "\\033").replace("\007", "\\007").replace("\n", "\\r\\n")
    # In pieces: a terminal takes only so much in one line.
    lines = raw.split("\\r\\n")
    for i in range(0, len(lines), 6): gmux("send", session, "--force", ("\\r\\n" if i else "") + "\\r\\n".join(lines[i:i + 6]))


def msg(kind, t): return f"blocked:kind={kind}:msg=" + base64.b64encode(t.encode()).decode()


# One small project, so that branch and changes are real.
shop = "/private/tmp/shop"        # its path is to be read on the card
os.mkdir(shop)
git = lambda *a: subprocess.run(["git", "-C", shop, "-c", "user.name=demo", "-c", "user.email=demo@example.com", *a], check=True, capture_output=True)
git("init", "-q", "-b", "checkout")
open(shop + "/cart.ts", "w").write("export const cart = []\n" * 12)
git("add", "-A"); git("commit", "-qm", "Cart")
open(shop + "/cart.ts", "a").write("export const total = () => 0\n" * 38)

real = scene.gmux
scene.gmux = lambda *a, **k: real(*[shop if x == "/tmp" else x for x in a], **k)
work = edit(op="add_space", name="Client Work", icon="briefcase.fill", color="orange")
lab = edit(op="add_space", name="Lab", icon="🧪", color="green")
a = fake("checkout", "claude", "Pay without an account", "working", context=46)
t = fake("tests", "bash", "npm test -- --watch", "", "--split", a)
r = fake("review", "codex", "Review the checkout", "working", "--split", t, "--down")
api = fake("api", "codex", "Add rate limits")
web = fake("web", "cursor-agent", "Polish the header", "working")
rel = fake("release", "claude", "Publish 2.4.0", context=71)
docs = fake("docs", "agy", "Write the guide")
pay = fake("payroll", "claude", "Salaries for December", context=18)
fake("invoices", "claude", "Export to PDF", "", "--space", work, context=12)
fake("shader", "agy", "Water", "working", "--space", lab)
edit(op="group", tabs=[tab(api), tab(web)], name="Backend", color="purple")
edit(op="set", id=tab(docs), color="teal")

def write():
    show(a, f"""
{D}>{_} let people pay without an account, and keep the cart
  when they sign in later

{M}●{_} I looked at how the cart is kept today. It lives in
  the session, so it is lost at login. I will move it behind
  one function and join both carts there.

{G}●{_} {B}Update{_}(src/cart.ts)
  ⎿  Added {B}38{_} lines, removed {B}4{_} lines
      12   {R}- const cart = session.cart{_}
      12   {G}+ export async function cartOf(v: Visitor) {{{_}
      13   {G}+   const own = await carts.find(v.id){_}
      14   {G}+   return v.account ? join(own, v.account) : own{_}
      15   {G}+ }}{_}

{G}●{_} {B}Update{_}(src/checkout/guest.ts)
  ⎿  Added {B}61{_} lines
      {G}+ export const guest = step(async (order) => {{{_}
      {G}+   const email = await ask("Your e-mail?"){_}
      {G}+   return order.with({{ email, account: null }}){_}
      {G}+ }}){_}

{G}●{_} {B}Bash{_}(npm test -- cart checkout)
  ⎿  {G}42 passed{_} in 1.8 s

{M}✻{_} {M}Joining carts…{_} {D}(1m 12s · esc to interrupt){_}

{D}──────────────────────────────────────────────────────────{_}
❯ 
{D}──────────────────────────────────────────────────────────{_}
""", "working")
    show(t, f"""
{D}$ npm test -- --watch{_}

 {G}✓{_} cart keeps its items {D}(12){_}
 {G}✓{_} cart joins at login {D}(8){_}
 {G}✓{_} guest pays with a card {D}(14){_}
 {G}✓{_} receipt goes to the address {D}(6){_}
 {G}✓{_} prices are never negative {D}(2){_}

 Files   {G}5 passed{_}
 Tests   {G}42 passed{_}
 Time    1.84 s

 {C}Waiting for changes…{_}
""")
    show(r, f"""
{B}›{_} review the changes in checkout

• Read {C}src/cart.ts{_} and {C}src/checkout/guest.ts{_}

• {Y}One thing:{_} two tabs of the same visitor can
  join their carts at once. A unique key on
  {C}(visitor, item){_} makes that safe.

• {D}Checking the tests for it…{_}
""", "working")
    line, dots = "─" * 60, "╌" * 60
    show(rel, "\n".join([line, " Bash command", " Publish version 2.4.0", dots, " npm publish --access public", dots, " Do you want to proceed?", " ❯ 1. Yes",
                     "   2. Yes, and don’t ask again for: npm publish", "   3. No", "", " esc to cancel"]), msg("permission", "Bash: npm publish --access public"))
    show(pay, "\n".join(f"\033[3{1 + i % 6}m{n:<18}{s:>10}   paid on the {i + 3}rd   account {i * 7919 + 1000000}{_}" for i, (n, s) in enumerate([("Sample Person", "00 000")] * 30)))


log = open(HOME + "/out", "w")
app = subprocess.Popen([APP + "gmux-app"], env={**os.environ, "GMUX_TEST": "shots"}, stdout=log, stderr=subprocess.DEVNULL)
raw, done = HOME + "/raw/", {}
os.makedirs(raw)
try:
    end = time.time() + 60
    while time.time() < end and "last" not in done:
        for l in open(HOME + "/out"):
            w = l.split()
            if len(w) == 3 and w[0] == "shot" and w[1] not in done:
                done[w[1]] = True
                # The window has its size now, and the lines fit its parts.
                if w[1] == "ready": write()
                if w[2] != "0": subprocess.run(["screencapture", "-x", "-o", "-l" + w[2], raw + w[1] + ".png"], check=True)
        time.sleep(0.05)
finally:
    app.terminate(); app.wait()
    real("kill", "--all"); time.sleep(0.5)
    subprocess.run([APP + "gmux", "stop"])
assert "last" in done, "the app did not get through"

os.makedirs(OUT, exist_ok=True)
for f in sorted(os.listdir(raw)):
    # All on the same ground and of one shape, the small ones closer.
    wide = int(subprocess.run(["magick", "identify", "-format", "%w", raw + f], capture_output=True, text=True).stdout)
    W, H = (1440, 920) if wide > 900 else (1008, 644) if wide > 600 else (720, 460)
    subprocess.run(f"magick '{raw}{f}' +profile '*' -resize '{W * 9 // 10}x{H * 9 // 10}>' \\( +clone -background black -shadow 60x22+0+14 \\) +swap -background none -layers merge +repage '{raw}s.png' && "
                   f"magick -size {W}x{H} gradient:'#5a4a9e'-'#1b1538' '{raw}s.png' -gravity center -composite -strip -define png:compression-level=9 '{OUT}{f}' && rm '{raw}s.png'", shell=True, check=True, stderr=subprocess.DEVNULL)
    print(f, os.path.getsize(OUT + f) // 1024, "KB")
shutil.rmtree(HOME); shutil.rmtree(shop)
