#!/bin/bash
# "Quit gmux Completely" leaves nothing running, and sessions come back:
# tests/quit.sh path/to/gmux.app
A=$(cd "$1" && pwd)/Contents/MacOS || exit 1
R=0
bad() { echo "BAD  quit: $*"; R=1; }
for how in normal hangs; do
  D=$(mktemp -d /tmp/gmux-quit.XXXX); mkdir "$D/s"; export GMUX_SOCKET=$D/s/s.sock
  "$A/gmux" new -n shell -C /tmp -- /bin/bash --norc -i >/dev/null
  "$A/gmux" new -n busy -- /bin/sh -c 'sleep 987; true' >/dev/null
  service=$("$A/gmux" status | sed 's/.*"pid":\([0-9]*\).*/\1/'); keeper=$(cd "$D/s" && lsof -t s.keep.lock | grep -vx "$service")
  pids="$service $keeper $(pgrep -P "$(echo $keeper | tr ' ' ,)")"
  [ "$(echo $pids | wc -w)" -ge 4 ] || bad "$how: found only $pids"
  GMUX_TEST=quit "$A/gmux-app" >"$D/out" 2>"$D/err" & P=$!
  if [ $how = hangs ]; then for _ in $(seq 50); do grep -q asks "$D/out" && break; sleep .05; done; kill -STOP "$service"; fi
  for _ in $(seq 150); do kill -0 $P 2>/dev/null || break; sleep .1; done
  kill -0 $P 2>/dev/null && { bad "$how: the app is still there"; kill $P; }
  sleep .5
  for p in $pids; do kill -0 $p 2>/dev/null && { bad "$how: left $(ps -o pid=,command= -p $p)"; kill -9 $p; }; done
  grep -q "asks: Quit gmux and stop everything" "$D/out" || bad "$how: did not ask"
  [ $how = normal ] && grep -h asks -A9 "$D/out"
  sleep .5; [ "$("$A/gmux" status)" = "{}" ] || bad "$how: a service came back"
  "$A/gmux" ls 2>/dev/null | grep -q shell || bad "$how: the shell is not opened again"
  "$A/gmux" stop; rm -r "$D"
done
defaults delete gmux-test 2>/dev/null
[ $R = 0 ] && echo "ok  quits completely, also when the service hangs, and opens again"
exit $R
