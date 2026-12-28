#!/bin/bash
# From the disk image into a folder of our own: tests/install.sh path/to/gmux.app
[ -e /Volumes/gmux ] && { echo "BAD  install: a disk named gmux is there already"; exit 1; }
A=$(cd "$1" && pwd); R=0; cd "$(dirname "$0")/.."
D=$(mktemp -d /tmp/gmux-install.XXXX); mkdir "$D/s" "$D/apps"
export GMUX_SOCKET=$D/s/s.sock GMUX_APPS=$D/apps
bad() { echo "BAD  install: $*"; R=1; }
version() { defaults read "$D/apps/gmux.app/Contents/Info" CFBundleShortVersionString 2>/dev/null; }
app() { pgrep -f "$D/apps/gmux.app/Contents/MacOS/gmux-app"; }
SIGN= scripts/dmg.sh "$A" "$D/gmux.dmg" >/dev/null || bad "no image"
now=$(defaults read "$A/Contents/Info" CFBundleShortVersionString)
go() { # what is expected
  hdiutil attach -quiet -noautoopen "$D/gmux.dmg"
  GMUX_TEST=install /Volumes/gmux/gmux.app/Contents/MacOS/gmux-app 2>"$D/err" || bad "$1: $(tail -2 "$D/err")"
  for _ in $(seq 100); do [ -n "$(app)" ] && [ ! -e /Volumes/gmux ] && break; sleep .1; done
  [ -n "$(app)" ] || bad "$1: not opened"
  [ -e /Volumes/gmux ] && { bad "$1: the disk is still there"; hdiutil detach -quiet /Volumes/gmux; }
  [ "$(version)" = "$now" ] || bad "$1: $(version) is there"
  codesign --verify --strict --deep "$D/apps/gmux.app" || bad "$1: damaged"
  [ "$(ls -A "$D/apps")" = gmux.app ] || bad "$1: left $(ls -A "$D/apps")"
}
go new
kill $(app); "$D/apps/gmux.app/Contents/MacOS/gmux" stop
# An older one in use, with a session that has to go on. In a folder of its own and
# made before it is opened: macOS may protect an app from changes once it was.
mkdir "$D/two"; ditto "$A" "$D/two/gmux.app"
plutil -replace CFBundleShortVersionString -string 0.0.1 "$D/two/gmux.app/Contents/Info.plist" || bad "no older one"
codesign --force -s - "$D/two/gmux.app" 2>/dev/null
mv "$D/apps" "$D/one"; mv "$D/two" "$D/apps"
GMUX_TEST=install "$D/apps/gmux.app/Contents/MacOS/gmux-app" 2>/dev/null &
for _ in $(seq 50); do [ -n "$(app)" ] && [ -S "$GMUX_SOCKET" ] && break; sleep .1; done; sleep 1
[ "$(version)" = 0.0.1 ] || bad "the older one is $(version)"
G=$D/apps/gmux.app/Contents/MacOS/gmux
"$G" new -n goes -- /bin/sleep 987 >/dev/null; was=$("$G" ls --json | grep -o '"pid":[0-9]*'); one=$(app)
go update
[ "$("$G" ls --json | grep -o '"pid":[0-9]*')" = "$was" ] || bad "the session did not go on"
[ -n "$one" ] && kill -0 $one 2>/dev/null && bad "the old window is still there"
go again
kill $(app); "$G" kill --all; sleep .5; "$G" stop
rm -r "$D"; defaults delete gmux-test 2>/dev/null
[ $R = 0 ] && echo "ok  installs, updates and opens from the disk image, which goes away"
exit $R
