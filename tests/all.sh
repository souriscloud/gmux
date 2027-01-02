#!/bin/bash
# Everything before a release. What does not disturb each other runs side by
# side, timing runs alone. With a path, that app is tested instead of a new one.
cd "$(dirname "$0")/.." || exit 1
L=$(mktemp -d /tmp/gmux-all.XXXX); BAD=0
reports() { ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -c gmux; }
WAS=$(reports); APP=${1:-$L/gmux.app}
[ -n "$1" ] || scripts/app.sh "$APP" >"$L/build" 2>&1 || { cat "$L/build"; exit 1; }
# On a Mac for tests without Rust: with an app and target/release/gmux copied there.
RUST=$(command -v cargo); [ -z "$RUST" ] && echo "no cargo: unit tests left out" || cargo build -q --release || exit 1

run() { local n=$1; shift; { "$@" >"$L/$n" 2>&1; echo $? >"$L/$n.code"; } & }
show() { for n in "$@"; do
  if [ "$(cat "$L/$n.code")" = 0 ]; then echo "ok   $n: $(tail -1 "$L/$n" | cut -c1-110)"; else echo "BAD  $n"; tail -15 "$L/$n"; BAD=1; fi
done; }

if [ -n "$RUST" ]; then run unit cargo test -q; fi; run walk bash tests/walk.sh "$APP"
for t in check restart refresh; do run $t python3 tests/e2e.py $t; done
run careful python3 tests/careful.py
wait; show ${RUST:+unit} walk check restart refresh careful
# Alone: macOS runs short of terminals for everybody while it opens hundreds a second.
run stress python3 tests/e2e.py stress; wait; show stress
run control python3 tests/control.py "$APP"; run ssh python3 tests/ssh.py "$APP"; run ask python3 tests/ask.py "$APP"; run reply python3 tests/reply.py; for t in claude codex overview unlock; do run limits-$t python3 tests/limits.py $t; done; run overview python3 tests/overview.py "$APP"; run cards python3 tests/cards.py "$APP"; run glass python3 tests/glass.py "$APP"; run health python3 tests/health.py "$APP"; run keep python3 tests/keep.py; run quit bash tests/quit.sh "$APP"; run install bash tests/install.sh "$APP"; wait; show control ssh ask reply limits-{claude,codex,overview,unlock} overview cards glass health keep quit install
export ROUNDS=${ROUNDS:-6} SECS=${SECS:-4}
run stall python3 tests/stall.py; run soak python3 tests/soak.py
wait; show stall soak
run soak-app python3 tests/soak-app.py "$APP" tabs palette output world
wait; show soak-app
run measure python3 tests/e2e.py measure
wait; show measure; cat "$L/measure"
[ "$(reports)" = "$WAS" ] || { echo "BAD  a new crash report in ~/Library/Logs/DiagnosticReports"; BAD=1; }
pgrep -lf "release/gmux (serve|keep)|gmux-(walk|quit|install|soak|e2e|all)" && { echo "BAD  left running"; BAD=1; }
[ $BAD = 0 ] && { rm -r "$L"; echo "all good"; } || echo "see $L"
exit $BAD
