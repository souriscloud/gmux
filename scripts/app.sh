#!/bin/sh
# Build build/gmux.app from the Rust service and the Swift app.
set -e
cd "$(dirname "$0")/.."
[ -f .deps/vt/lib/libghostty-vt.a ] || scripts/deps.sh vt
KIT=.deps/ghostty/macos/GhosttyKit.xcframework/macos-arm64
[ -d "$KIT" ] || scripts/deps.sh kit
cargo build -q --release
APP=${1:-build/gmux.app}
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 app/*.swift -o "$APP/Contents/MacOS/gmux-app.new" \
  -I "$KIT/Headers" "$KIT/libghostty-internal.a" -lc++ \
  -framework AppKit -framework Metal -framework MetalKit -framework QuartzCore -framework CoreText -framework Carbon \
  -framework IOSurface -framework UniformTypeIdentifiers -framework GameController -framework Security -framework LocalAuthentication -framework LocalAuthenticationEmbeddedUI
mv "$APP/Contents/MacOS/gmux-app.new" "$APP/Contents/MacOS/gmux-app"
# Replaced, not overwritten: a running service keeps its old copy.
cp target/release/gmux "$APP/Contents/MacOS/gmux.new"
mv "$APP/Contents/MacOS/gmux.new" "$APP/Contents/MacOS/gmux"
cp app/Info.plist "$APP/Contents/Info.plist"
VERSION=${VERSION:-$(sed -n 's/^version = "\(.*\)"/\1/p' crates/gmux/Cargo.toml | head -1)}
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
xcrun actool app/gmux.icon --compile "$APP/Contents/Resources" --app-icon gmux --platform macosx --target-device mac \
  --minimum-deployment-target 26.0 --output-partial-info-plist /dev/null --errors --warnings >/dev/null
rsync -a --delete .deps/kit/share/ghostty .deps/kit/share/terminfo "$APP/Contents/Resources/"
# All that Ghostty can do, under the name that every other machine knows as well
# (see identify() in service.rs).
TI="$APP/Contents/Resources/terminfo"
TERMINFO="$TI" /usr/bin/infocmp -x xterm-ghostty | sed 's/^xterm-ghostty|.*/xterm-256color|xterm with everything Ghostty can do,/' > "$APP/ti.src"
/usr/bin/tic -x -o "$TI" "$APP/ti.src"
rm "$APP/ti.src"
[ -f "$TI/78/xterm-256color" ]
cp CHANGELOG.md "$APP/Contents/Resources/"
rsync -a --delete shell "$APP/Contents/Resources/"
cp app/Licences.txt "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
# SIGN: a Developer ID for a release, nobody for a build to try.
if [ -n "$SIGN" ]; then set -- --timestamp --options runtime --entitlements app/gmux.entitlements; else set --; fi
codesign --force --sign "${SIGN:--}" "$@" --identifier cloud.souris.gmux "$APP/Contents/MacOS/gmux"
codesign --force --sign "${SIGN:--}" "$@" "$APP"
echo "built $APP"
