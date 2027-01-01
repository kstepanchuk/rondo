#!/bin/bash
# Builds the isolated Apple Silicon Blood preview; does not touch stable dist/.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
VERSION="${1:-0.3.0-alpha.5}"
if [ "$#" -gt 0 ]; then shift; fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+-alpha\.[0-9]+$ ]] || { echo 'Expected X.Y.Z-alpha.N' >&2; exit 2; }
BASE="${VERSION%-alpha.*}"
OUT="$ROOT/dist-blood/$VERSION"
TARGET_MACOS="${RONDO_TARGET_MACOS:-15.0}"
if [ "${RONDO_PUBLIC_PREVIEW:-0}" = "1" ] && { [ "${RONDO_BUNDLE_ENGINES:-0}" = "1" ] || [ -n "${RONDO_MEDIA_HELPER:-}" ] || [ -n "${RONDO_PREBUILT_ENGINES_APP:-}" ]; }; then
  echo "Public preview must not contain uncleared vendor engines" >&2; exit 2
fi
PYTHON="${RONDO_PYTHON:-python3}"
[[ "$TARGET_MACOS" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Invalid target macOS" >&2; exit 2; }
APP="$OUT/Rondo Blood Preview.app"
# Build a new staging folder only. Fail if a prior result exists instead of deleting it.
if [ -e "$APP" ]; then echo "Move the previous preview out of $OUT before rebuilding" >&2; exit 2; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
SWIFT_FLAGS=(-Xswiftc -debug-prefix-map -Xswiftc "$ROOT=." -Xswiftc -file-prefix-map -Xswiftc "$ROOT=.")
swift build -c release --arch arm64 "${SWIFT_FLAGS[@]}"
BIN="$(swift build -c release --arch arm64 "${SWIFT_FLAGS[@]}" --show-bin-path)/Rondo"
cp "$BIN" "$APP/Contents/MacOS/Rondo"
if [ "${RONDO_PUBLIC_PREVIEW:-0}" = "1" ]; then
  # The release linker's debug map can retain absolute source paths despite
  # compiler prefix mapping. Strip debug/local symbols before signing.
  /usr/bin/strip -S -x "$APP/Contents/MacOS/Rondo"
fi
sed "s/__VERSION__/$BASE/g" Resources/Info.plist > "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Rondo Blood Preview' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Rondo Blood Preview' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier io.github.kstepanchuk.rondo.bloodpreview' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $TARGET_MACOS" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :RondoReleaseChannel string blood-preview' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :RondoPreviewVersion string $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :NSServices:0:NSMenuItem:default Rondo Blood Preview…' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :NSServices:0:NSPortName Rondo Blood Preview' "$APP/Contents/Info.plist"
"$ROOT/scripts/build-blood-core.sh" "$APP/Contents/MacOS/rondo-blood-core"
# Include the compiler/runtime license and package provenance, not the compiler itself.
BLOOD_ROOT="$HOME/.blood/toolchains/v0.0.30"
mkdir -p "$APP/Contents/Resources/BloodNotices"
for f in LICENSE THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt; do
  cp "$BLOOD_ROOT/$f" "$APP/Contents/Resources/BloodNotices/$f"
done
cp BloodCore/package.lock "$APP/Contents/Resources/BloodNotices/package.lock"
cp LICENSE "$APP/Contents/Resources/Rondo-LICENSE.txt"
# Short factual notice travels inside the signed app rather than a detached file.
sed "s/__VERSION__/$VERSION/g" Resources/dmg/blood-start.html > "$APP/Contents/Resources/Getting-Started.html"
# App icon and App Intents metadata (same mechanism as stable).
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ICONSET="$TMP/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
printf '%s' '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutsProvider","AppShortcutProviding","AnyResolverProviding","DynamicOptionsProvider","_IntentValueRepresentable","AppIntentsPackage"]' > "$TMP/protocols.json"
swiftc -sdk "$(xcrun --show-sdk-path)" -target arm64-apple-macos15.0 -swift-version 5 -parse-as-library \
  -module-name Rondo -wmo -c "$ROOT"/Sources/Rondo/*.swift -o "$TMP/Rondo.o" \
  -emit-const-values-path "$TMP/Rondo.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$TMP/protocols.json"
ls "$ROOT"/Sources/Rondo/*.swift > "$TMP/sources.txt"
echo "$TMP/Rondo.swiftconstvalues" > "$TMP/constvals.txt"
xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" \
  --toolchain-dir "$(dirname "$(dirname "$(xcrun --find swiftc)")")" --module-name Rondo \
  --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
  --platform-family macOS --deployment-target 15.0 --target-triple arm64-apple-macos15.0 \
  --source-file-list "$TMP/sources.txt" --swift-const-vals-list "$TMP/constvals.txt" --binary-file "$TMP/Rondo.o"
test -f "$APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
# Optional fully bundled local experimental build; the independent tool packager enforces its own provenance.
if [ -n "${RONDO_MEDIA_HELPER:-}" ] && [ "${RONDO_BUNDLE_ENGINES:-0}" != "1" ]; then
  echo "RONDO_MEDIA_HELPER requires RONDO_BUNDLE_ENGINES=1" >&2; exit 2
fi
if [ "${RONDO_BUNDLE_ENGINES:-0}" = "1" ]; then
  if [ -n "${RONDO_PREBUILT_ENGINES_APP:-}" ]; then
    # Reuse a locally verified, signed engine payload from the same packager.
    codesign --verify --deep --strict "$RONDO_PREBUILT_ENGINES_APP"
    mkdir -p "$APP/Contents/Helpers"
    ditto "$RONDO_PREBUILT_ENGINES_APP/Contents/Helpers/RondoEngines" "$APP/Contents/Helpers/RondoEngines"
    ditto "$RONDO_PREBUILT_ENGINES_APP/Contents/Resources/RondoEngineProvenance" "$APP/Contents/Resources/RondoEngineProvenance"
  else
    "$PYTHON" scripts/bundle-engines.py --app "$APP" --local-only "$@"
  fi
  if [ -n "${RONDO_MEDIA_HELPER:-}" ]; then
    "$PYTHON" scripts/register-media-helper.py --app "$APP" --helper "$RONDO_MEDIA_HELPER" --target "$TARGET_MACOS"
  fi
  # Reject incomplete portable builds and refuse a higher minimum than requested.
  "$PYTHON" - "$APP/Contents/Resources/RondoEngineProvenance/manifest.json" "$TARGET_MACOS" <<'PYMIN'
import json, sys, re
m = json.load(open(sys.argv[1]))
assert m['architecture'] == 'arm64' and not m['missing']
v = m['minimum_macos']
assert re.fullmatch(r'\d+\.\d+(?:\.\d+)?', v)
def ver(s): return tuple(map(int, (s+'.0.0').split('.')[:3]))
if ver(v) > ver(sys.argv[2]):
    raise SystemExit(f'Bundled engines require macOS {v}; target is {sys.argv[2]}. Rebuild compatible engines, do not edit Mach-O headers.')
PYMIN
fi
# Fail closed on developer-private source paths in public release resources/binaries.
if [ "${RONDO_PUBLIC_PREVIEW:-0}" = "1" ]; then
  "$PYTHON" - "$APP" "$ROOT" "$HOME" <<'PYPRIV'
from pathlib import Path
import sys
app=Path(sys.argv[1])
root=sys.argv[2]
paths={root,sys.argv[3],"/Users/"}
if root.startswith("/private/tmp/"):
    paths.add(root[len("/private"):])
for f in app.rglob("*"):
    if f.is_symlink() or not f.is_file(): continue
    data=f.read_bytes()
    if any(p.encode(enc) in data for p in paths for enc in ("utf-8","utf-16-le","utf-16-be")):
        raise SystemExit(f"Private source path found in release file: {f.relative_to(app)}")
PYPRIV
fi
# Audit every nested arm64 executable/library (including vendor apps), not just entry points.
"$PYTHON" scripts/audit-macos-compat.py --app "$APP" --target "$TARGET_MACOS" --json "$OUT/compatibility.json"
codesign --force --options runtime --entitlements Resources/Rondo.entitlements --sign - "$APP/Contents/MacOS/Rondo"
codesign --force --options runtime --entitlements Resources/Rondo.entitlements --sign - "$APP"
codesign --verify --deep --strict "$APP"
"$APP/Contents/MacOS/Rondo" doctor
scripts/test-blood-preview.sh "$APP"
if [ "${RONDO_BUNDLE_ENGINES:-0}" = "1" ]; then scripts/test-bundled-engines.sh "$APP"; fi
if [ -n "${RONDO_MEDIA_HELPER:-}" ]; then scripts/test-media-extras.sh "$APP"; fi
DMG="$OUT/Rondo-Blood-$VERSION.dmg"
if [ "${RONDO_PUBLIC_PREVIEW:-0}" = "1" ]; then
  [ ! -e "$APP/Contents/Helpers/RondoEngines" ] && [ ! -e "$APP/Contents/Resources/RondoEngineProvenance" ] || { echo "Vendor engines in public preview" >&2; exit 1; }
  "$ROOT/scripts/make-blood-dmg.sh" "$APP" "$VERSION" "$DMG"
else
  mkdir -p "$TMP/dmg"
  ditto "$APP" "$TMP/dmg/Rondo Blood Preview.app"
  ln -s /Applications "$TMP/dmg/Applications"
  hdiutil create -quiet -volname 'Rondo Blood Preview' -srcfolder "$TMP/dmg" -fs HFS+ -format UDZO "$DMG"
fi
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
printf 'Preview: %s\n' "$DMG"
