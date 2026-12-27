#!/bin/sh
# Build, sign, notarize and publish the version in crates/gmux/Cargo.toml.
# Needs a Developer ID, `gh`, and NOTARYTOOL_PROFILE (may be in .env).
# `scripts/release.sh --dry` stops before anything is published.
set -e
cd "$(dirname "$0")/.."
[ -f .env ] && . ./.env
: "${NOTARYTOOL_PROFILE:?name of the notarytool keychain profile}"
REPO=souriscloud/gmux
V=$(sed -n 's/^version = "\(.*\)"/\1/p' crates/gmux/Cargo.toml | head -1)
NOTES=$(awk -v v="## $V" '$0==v{on=1;next} /^## /{on=0} on' CHANGELOG.md)
[ -n "$NOTES" ] || { echo "CHANGELOG.md says nothing about $V"; exit 1; }
GH_TOKEN=$(gh auth token --hostname github.com --user souriscloud); export GH_TOKEN
if [ "$1" != --dry ]; then
  [ -z "$(git status --porcelain)" ] || { echo "commit first"; exit 1; }
  git fetch -q origin
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "push main first"; exit 1; }
  gh release view "v$V" -R $REPO >/dev/null 2>&1 && { echo "v$V is out already"; exit 1; }
fi
SIGN=$(security find-identity -v -p codesigning | sed -n 's/.*) \([0-9A-F]*\) "Developer ID Application.*(26GLU32796)".*/\1/p' | head -1)
[ -n "$SIGN" ] || { echo "no Developer ID"; exit 1; }
export SIGN
OUT=build/release/$V
rm -rf "$OUT"; mkdir -p "$OUT"
scripts/app.sh "$OUT/gmux.app"
codesign --verify --strict --deep "$OUT/gmux.app"
ditto -c -k --keepParent "$OUT/gmux.app" "$OUT/gmux.zip"
xcrun notarytool submit "$OUT/gmux.zip" --keychain-profile "$NOTARYTOOL_PROFILE" --wait | tee "$OUT/notary.txt"
grep -q "status: Accepted" "$OUT/notary.txt"
xcrun stapler staple -q "$OUT/gmux.app"
spctl --assess --type execute "$OUT/gmux.app"
# Again, now with the ticket in it.
rm "$OUT/gmux.zip"
ditto -c -k --keepParent "$OUT/gmux.app" "$OUT/gmux.zip"
scripts/dmg.sh "$OUT/gmux.app" "$OUT/gmux.dmg"
xcrun notarytool submit "$OUT/gmux.dmg" --keychain-profile "$NOTARYTOOL_PROFILE" --wait | tee "$OUT/notary-dmg.txt"
grep -q "status: Accepted" "$OUT/notary-dmg.txt"
xcrun stapler staple -q "$OUT/gmux.dmg"
spctl --assess --type open --context context:primary-signature "$OUT/gmux.dmg"
rm -r "$OUT/gmux.app"        # or Spotlight finds two
[ "$1" = --dry ] && { echo "ready: $OUT"; exit; }
# People take the disk image; installed copies update from the zip.
gh release create "v$V" "$OUT/gmux.dmg" "$OUT/gmux.zip" -R $REPO --target "$(git rev-parse HEAD)" --title "gmux $V" --notes "$NOTES"
