#!/bin/sh
# The disk image people install from: scripts/dmg.sh gmux.app gmux.dmg
# SIGN as in app.sh. Needs `uv` for dmgbuild, which writes how Finder shows it.
set -e
cd "$(dirname "$0")/.."
APP=$1; OUT=$2
PY=.deps/dmg/bin/python
if [ ! -x "$PY" ]; then
  uv venv -q --python 3.12 .deps/dmg
  uv pip install -q --python "$PY" dmgbuild==2.0.0 ds-store==1.3.4 mac-alias==2.2.4
fi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
swift scripts/dmg-art.swift "$T"
cat > "$T/settings.py" <<S
format = "ULFO"
filesystem = "HFS+"
files = ["$(cd "$APP" && pwd)"]
symlinks = {"Applications": "/Applications"}
# No hide_extensions: its mark on the app fails the strict check of the updater.
icon = "$(cd "$APP" && pwd)/Contents/Resources/gmux.icns"
background = "$T/art.png"
window_rect = ((240, 220), (660, 452))
default_view = "icon-view"
show_toolbar = show_sidebar = show_status_bar = show_tab_view = show_pathbar = False
icon_size = 128
text_size = 13
icon_locations = {"gmux.app": (180, 235), "Applications": (480, 235)}
S
rm -f "$OUT"
"$PY" -m dmgbuild -s "$T/settings.py" gmux "$OUT" >/dev/null
[ -z "$SIGN" ] || codesign --force --timestamp --sign "$SIGN" --identifier cloud.souris.gmux.dmg "$OUT"
echo "built $OUT"
