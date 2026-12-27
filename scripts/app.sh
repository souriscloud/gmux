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
  -framework IOSurface -framework UniformTypeIdentifiers -framework GameController
mv "$APP/Contents/MacOS/gmux-app.new" "$APP/Contents/MacOS/gmux-app"
# Replaced, not overwritten: a running service keeps its old copy.
cp target/release/gmux "$APP/Contents/MacOS/gmux.new"
mv "$APP/Contents/MacOS/gmux.new" "$APP/Contents/MacOS/gmux"
cp app/Info.plist "$APP/Contents/Info.plist"
xcrun actool app/gmux.icon --compile "$APP/Contents/Resources" --app-icon gmux --platform macosx --target-device mac \
  --minimum-deployment-target 26.0 --output-partial-info-plist /dev/null --errors --warnings >/dev/null
rsync -a --delete .deps/kit/share/ghostty .deps/kit/share/terminfo "$APP/Contents/Resources/"
cp .deps/ghostty/LICENSE "$APP/Contents/Resources/ghostty-LICENSE.txt"
codesign --force --sign - "$APP/Contents/MacOS/gmux"
codesign --force --sign - "$APP"
echo "built $APP"
