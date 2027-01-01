#!/bin/bash
# Exercise the relocated engines directly and through Rondo's existing CLI.
set -euo pipefail
APP="$(cd "${1:?Usage: test-bundled-engines.sh /path/to/Rondo.app}" && pwd)"
E="$APP/Contents/Helpers/RondoEngines"
R="$APP/Contents/MacOS/Rondo"
P="$APP/Contents/Resources/RondoEngineProvenance"
[ -s "$P/manifest.json" ]
# Deliberately exclude all third-party executable locations. The test scripts use
# explicit bundled paths; Rondo is expected to resolve the same bundled paths.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
T="$(mktemp -d /tmp/rondo-engine-smoke.XXXXXX)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/out" "$T/office" "$T/calibre"
export HOME="$T/home" CALIBRE_CONFIG_DIRECTORY="$T/calibre"
export CFFIXED_USER_HOME="$T/home"
cd "$T"
# Verify manifest integrity and avoid treating absent engine files as passing tests.
/usr/bin/python3 - "$E" "$P" <<'PY'
import hashlib,json,pathlib,sys
root=pathlib.Path(sys.argv[1]); m=json.loads((pathlib.Path(sys.argv[2])/'manifest.json').read_text())
assert m['architecture']=='arm64'
assert not m['missing'], m['missing']
import os
limit = os.environ.get('RONDO_TEST_MAX_MACOS')
if limit:
    version_tuple=lambda v:tuple(int(x) for x in v.split('.'))+(0,)*(3-len(v.split('.')))
    assert version_tuple(m['minimum_macos']) <= version_tuple(limit), m['minimum_macos']
for f in m['files']:
    data=(root/f['path']).read_bytes()
    assert hashlib.sha256(data).hexdigest()==f['bundled_sha256'],f['path']
assert {x for x in m['apps']}=={'libreoffice','calibre'}
print('✓ bundle manifest and CLI SHA256')
PY
printf '# Rondo\n\nТест portable.\n' > "$T/doc.md"
"$E/bin/pandoc" --sandbox "$T/doc.md" -o "$T/portable.html"
grep -q 'Тест portable' "$T/portable.html"
printf 'P3\n2 2\n255\n255 0 0  0 255 0\n0 0 255  255 255 255\n' > "$T/tiny.ppm"
/usr/bin/sips -s format png "$T/tiny.ppm" --out "$T/photo.png" >/dev/null
"$E/bin/cwebp" -quiet "$T/photo.png" -o "$T/portable.webp"
[ -s "$T/portable.webp" ]
"$E/bin/ffmpeg" -nostdin -loglevel error -f lavfi -i testsrc=size=320x240:rate=25 -f lavfi -i sine=frequency=440 -t 1 -c:v libx264 -pix_fmt yuv420p -c:a aac "$T/video.mp4"
"$E/bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$T/video.mp4" | grep -q '^h264'
"$E/bin/ffmpeg" -nostdin -loglevel error -i "$T/video.mp4" -vn -c:a libmp3lame "$T/portable.mp3"
"$E/bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$T/portable.mp3" | grep -q '^mp3'
"$E/bin/ffmpeg" -nostdin -loglevel error -f lavfi -i testsrc=size=320x240:rate=25 -t 1 -c:v libsvtav1 -preset 12 -pix_fmt yuv420p "$T/av1.mkv" > "$T/av1.log" 2>&1 || { cat "$T/av1.log"; exit 1; }
"$E/bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$T/av1.mkv" | grep -q '^av1'
"$E/bin/7zz" a -bd "$T/portable.7z" "$T/doc.md" >/dev/null
"$E/bin/7zz" t -bd "$T/portable.7z" >/dev/null
"$E/apps/LibreOffice.app/Contents/MacOS/soffice" --headless --nologo --nodefault --nolockcheck --norestore "-env:UserInstallation=file://$T/office" --convert-to pdf --outdir "$T" "$T/portable.html"
[ -s "$T/portable.pdf" ]
"$E/apps/calibre.app/Contents/MacOS/ebook-convert" "$T/portable.html" "$T/portable.mobi" > "$T/calibre.log" 2>&1 || { cat "$T/calibre.log"; exit 1; }
[ -s "$T/portable.mobi" ]
echo '✓ all 7 bundled engine entry points execute without Homebrew PATH'
if [ "${RONDO_ENGINE_ONLY:-0}" = 1 ]; then exit 0; fi
"$R" doctor > "$T/doctor.txt"
for name in 'ffmpeg' 'pandoc' 'cwebp' '7-Zip' 'calibre' 'LibreOffice'; do
  grep -Fq "✓ $name" "$T/doctor.txt"
done
"$R" convert --to webp "$T/photo.png" --out "$T/out" >/dev/null
[ -s "$T/out/photo.webp" ]
"$R" convert --to html "$T/doc.md" --out "$T/out" >/dev/null
[ -s "$T/out/doc.html" ]
"$R" convert --to pdf "$T/doc.md" --out "$T/out" >/dev/null
[ -s "$T/out/doc.pdf" ]
"$R" convert --to mp3 "$T/video.mp4" --out "$T/out" >/dev/null
[ -s "$T/out/video.mp3" ]
"$R" run 7z "$T/doc.md" --out "$T/out" >/dev/null
"$E/bin/7zz" t -bd "$T/out/doc.7z" >/dev/null
"$R" convert --to epub "$T/portable.mobi" --out "$T/out" >/dev/null
[ -s "$T/out/portable.epub" ]
echo '✓ Rondo doctor, WebP/Markdown/PDF/video/7z/ebook conversions'
