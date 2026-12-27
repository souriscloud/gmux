#!/bin/bash
# The app goes through its features by itself: tests/walk.sh path/to/gmux.app
A=$(cd "$1" && pwd)/Contents/MacOS || exit 1
D=$(mktemp -d /tmp/gmux-walk.XXXX); export GMUX_SOCKET=$D/s/s.sock; mkdir "$D/s"
defaults delete gmux-test 2>/dev/null
python3 "$(dirname "$0")/scene.py" "$A/gmux" >/dev/null || exit 1
GMUX_TEST=walk "$A/gmux-app" >"$D/out" 2>"$D/err" & P=$!
for _ in $(seq 90); do sleep 1; grep -q "^walk:" "$D/out" && break; kill -0 $P 2>/dev/null || break; done
kill $P 2>/dev/null; wait $P 2>/dev/null
grep -E "BAD|^walk:" "$D/out" || { echo "walk: did not finish"; tail -5 "$D/out" "$D/err"; }
"$A/gmux" kill --all; sleep 1; "$A/gmux" stop; defaults delete gmux-test 2>/dev/null
grep -q "^walk: all" "$D/out"; R=$?
rm -r "$D"; exit $R
