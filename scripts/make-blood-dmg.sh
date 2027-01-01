#!/bin/bash
# Styled Blood preview DMG. Uses original layout dimensions, not Finder scripting.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?Usage: make-blood-dmg.sh /path/to/Rondo.app VERSION /path/to/output.dmg}"
VERSION="${2:?version required}"
OUTPUT="${3:?output path required}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+-alpha\.[0-9]+$ ]] || exit 2
[ ! -e "$OUTPUT" ] || { echo "Output already exists" >&2; exit 2; }
TMP="$(mktemp -d)"
MOUNT=""
cleanup() {
  if [ -n "$MOUNT" ]; then hdiutil detach "$MOUNT" >/dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT
mkdir -p "$TMP/stage/.background" "$TMP/art"
ditto "$APP" "$TMP/stage/Rondo Blood Preview.app"
ln -s /Applications "$TMP/stage/Applications"
sed "s/__VERSION__/$VERSION/g" "$ROOT/Resources/dmg/blood-start.html" > "$TMP/stage/Начало работы.html"
swift "$ROOT/scripts/make-blood-dmg-background.swift" "$TMP/art" "$VERSION"
for f in background background@2x; do
  sips -s format jpeg -s formatOptions 92 "$TMP/art/$f.png" --out "$TMP/art/$f.jpg" >/dev/null
  sips -s format tiff -s formatOptions lzw "$TMP/art/$f.jpg" --out "$TMP/art/$f-rgb.tiff" >/dev/null
done
tiffutil -cathidpicheck "$TMP/art/background-rgb.tiff" "$TMP/art/background@2x-rgb.tiff" -out "$TMP/stage/.background/background.tiff" >/dev/null
PYTHON="${RONDO_DMG_LAYOUT_PYTHON:-python3}"
DEPS="${RONDO_DMG_LAYOUT_DEPS:-$TMP/layout-deps}"
if [ -z "${RONDO_DMG_LAYOUT_DEPS:-}" ]; then
  "$PYTHON" -m pip install --require-hashes --no-deps --only-binary=:all: --target "$DEPS" -r "$ROOT/scripts/dmg-layout-requirements.txt"
fi
VOL="Rondo Blood $VERSION"
[ ! -e "/Volumes/$VOL" ] || { echo "Volume already mounted: $VOL" >&2; exit 2; }
hdiutil create -quiet -volname "$VOL" -srcfolder "$TMP/stage" -fs HFS+ -format UDRW "$TMP/layout.dmg"
hdiutil attach -quiet -nobrowse -noautoopen "$TMP/layout.dmg"
MOUNT="/Volumes/$VOL"
test -d "$MOUNT/Rondo Blood Preview.app"
PYTHONPATH="$DEPS" "$PYTHON" "$ROOT/scripts/write-blood-dmg-layout.py" --volume "$MOUNT" --template "$ROOT/Resources/dmg/DS_Store"
hdiutil detach "$MOUNT" -quiet; MOUNT=""
hdiutil convert "$TMP/layout.dmg" -quiet -format UDZO -o "$OUTPUT"
test -s "$OUTPUT"
