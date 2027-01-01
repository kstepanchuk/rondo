#!/bin/bash
# Build the optional HAP/HDR helper without modifying the main FFmpeg bundle.
# Local/private testing only; no binary redistribution is authorized by this script.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:?Usage: build-media-helper.sh /absolute/path/ffmpeg-media}"
[[ "$OUTPUT" = /* ]] || { echo "Use an absolute output path" >&2; exit 2; }
[ ! -e "$OUTPUT" ] || { echo "Output already exists" >&2; exit 2; }
WORK="${RONDO_MEDIA_WORKDIR:-$(mktemp -d /tmp/rondo-media-build.XXXXXX)}"
CELLAR="${RONDO_MEDIA_CELLAR:-$WORK/Cellar}"
PY="${RONDO_MEDIA_PYTHON:-python3.13}"
mkdir -p "$WORK" "$CELLAR" "$WORK/static/include" "$WORK/static/lib/pkgconfig" "$WORK/bin"
"$PY" "$ROOT/scripts/fetch-sequoia-bottles.py" --cellar "$CELLAR" x264 snappy zimg pkgconf
SHA=05ee0b03119b45c0bdb4df654b96802e909e0a752f72e4fe3794f487229e5a41
ARCHIVE="$WORK/ffmpeg-8.0.1.tar.xz"
if [ ! -f "$ARCHIVE" ]; then
  /usr/bin/curl --fail --location --silent --show-error https://ffmpeg.org/releases/ffmpeg-8.0.1.tar.xz -o "$ARCHIVE"
fi
echo "$SHA  $ARCHIVE" | /usr/bin/shasum -a 256 -c -
[ ! -e "$WORK/ffmpeg-8.0.1" ] || { echo "Use a fresh build directory (source tree exists)" >&2; exit 2; }
/usr/bin/tar -xf "$ARCHIVE" -C "$WORK"
for name in x264 snappy zimg; do
  keg="$(find "$CELLAR/$name" -mindepth 1 -maxdepth 1 -type d | head -1)"
  cp -R "$keg/include/." "$WORK/static/include/"
  cp "$keg/lib/"*.a "$WORK/static/lib/"
  if [ -d "$keg/lib/pkgconfig" ]; then
    for f in "$keg/lib/pkgconfig/"*.pc; do
      sed -e "s|^prefix=.*|prefix=$WORK/static|" \
          -e 's|^libdir=.*|libdir=${prefix}/lib|' \
          -e 's|^includedir=.*|includedir=${prefix}/include|' \
          -e 's|-lstdc++|-lc++|g' "$f" > "$WORK/static/lib/pkgconfig/$(basename "$f")"
    done
  fi
done
# Only a build-time dependency; relocate the pinned pkgconf executable and its dylib.
K="$CELLAR/pkgconf/2.5.1"
cp "$K/bin/pkgconf" "$WORK/bin/pkgconf"
cp -L "$K/lib/libpkgconf.7.dylib" "$WORK/bin/libpkgconf.7.dylib"
/usr/bin/install_name_tool -change '@@HOMEBREW_CELLAR@@/pkgconf/2.5.1/lib/libpkgconf.7.dylib' '@loader_path/libpkgconf.7.dylib' "$WORK/bin/pkgconf"
/usr/bin/codesign -f -s - "$WORK/bin/pkgconf"
/usr/bin/codesign -f -s - "$WORK/bin/libpkgconf.7.dylib"
cd "$WORK/ffmpeg-8.0.1"
export MACOSX_DEPLOYMENT_TARGET=15.0 PKG_CONFIG_LIBDIR="$WORK/static/lib/pkgconfig"
./configure --prefix="$WORK/install" --arch=arm64 --target-os=darwin --cc=/usr/bin/clang \
  --pkg-config="$WORK/bin/pkgconf" --pkg-config-flags=--static \
  --extra-cflags="-mmacosx-version-min=15.0 -I$WORK/static/include" \
  --extra-ldflags="-mmacosx-version-min=15.0 -L$WORK/static/lib" --extra-libs="-lc++" \
  --disable-autodetect --disable-shared --enable-static --disable-network --disable-doc \
  --disable-debug --disable-ffplay --disable-ffprobe --disable-avdevice \
  --enable-gpl --enable-libsnappy --enable-libzimg --enable-libx264
make -j"${RONDO_MEDIA_JOBS:-4}" ffmpeg
/usr/bin/lipo -archs ffmpeg | grep -qx arm64
/usr/bin/xcrun vtool -show-build ffmpeg | grep -Eq 'minos[[:space:]]+15\.0([[:space:]]|$)'
/usr/bin/otool -L ffmpeg | tail -n +2 | grep -Ev '^[[:space:]]+(/usr/lib/|/System/Library/)' && {
  echo "Unexpected non-system linked library" >&2; exit 1;
}
./ffmpeg -hide_banner -encoders | grep -E '[[:space:]]hap[[:space:]]'
./ffmpeg -hide_banner -filters | grep -E '[[:space:]]zscale[[:space:]]'
mkdir -p "$(dirname "$OUTPUT")"
cp ffmpeg "$OUTPUT"
/usr/bin/codesign -f -s - "$OUTPUT"
/usr/bin/codesign --verify --strict "$OUTPUT"
# Keep upstream source/package metadata and notices beside the private artifact.
NOTICE="$OUTPUT.provenance"
mkdir -p "$NOTICE"
cp COPYING.GPLv2 COPYING.LGPLv2.1 LICENSE.md ffbuild/config.log "$NOTICE/"
for name in x264 snappy zimg pkgconf; do
  keg="$(find "$CELLAR/$name" -mindepth 1 -maxdepth 1 -type d | head -1)"
  mkdir -p "$NOTICE/$name"
  cp "$keg/rondo-bottle.json" "$NOTICE/$name/"
  cp "$keg/.brew/"*.rb "$NOTICE/$name/"
  for f in "$keg"/COPYING* "$keg"/LICENSE* "$keg"/NOTICE*; do
    [ -f "$f" ] && cp "$f" "$NOTICE/$name/" || true
  done
done
/usr/bin/shasum -a 256 "$OUTPUT" "$ARCHIVE" "$WORK/static/lib/"*.a > "$NOTICE/SHA256SUMS.txt"
printf '%s\n' 'PRIVATE LOCAL TEST BUILD. GPL-2.0-or-later FFmpeg + x264, zimg and Snappy statically linked.' \
  'These notices and provenance do not constitute complete corresponding source. Do not redistribute before completing the GPL source, build scripts, dependency licences, and patch audit.' > "$NOTICE/README.txt"
echo "Optional media helper: $OUTPUT (macOS 15.0 ARM64, no non-system dylibs); notices: $NOTICE"
