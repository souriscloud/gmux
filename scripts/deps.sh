#!/bin/sh
# Fetch the pinned toolchain and Ghostty source into .deps, and build the two
# Ghostty libraries: libghostty-vt (service) and GhosttyKit (Mac app).
set -e
cd "$(dirname "$0")/.."
ZIG=0.17.1
ZIG_SHA=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d
GHOSTTY=v1.4.0
D="$PWD/.deps"
mkdir -p "$D"
if [ ! -x "$D/zig/zig" ]; then
  curl -fL --retry 3 -o "$D/zig.tar.xz" "https://ziglang.org/download/$ZIG/zig-aarch64-macos-$ZIG.tar.xz"
  echo "$ZIG_SHA  $D/zig.tar.xz" | shasum -a 256 -c -
  mkdir -p "$D/zig"
  tar -xf "$D/zig.tar.xz" -C "$D/zig" --strip-components 1
  rm "$D/zig.tar.xz"
fi
[ -d "$D/ghostty" ] || git clone -q --depth 1 --branch "$GHOSTTY" https://github.com/ghostty-org/ghostty.git "$D/ghostty"
export ZIG_GLOBAL_CACHE_DIR="$D/zig-cache"
cd "$D/ghostty"
case "${1:-all}" in
  fetch) ;;
  vt) "$D/zig/zig" build -Demit-lib-vt -Doptimize=ReleaseFast -p "$D/vt" ;;
  kit) "$D/zig/zig" build -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Dsentry=false -Di18n=false -Doptimize=ReleaseFast -p "$D/kit" ;;
  all) cd ../..; "$0" vt; "$0" kit ;;
esac
