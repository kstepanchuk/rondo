#!/bin/bash
# Real synthetic fixture tests through the public CLI (same catalog as the wheel).
set -euo pipefail
APP="${1:?Usage: test-media-extras.sh /path/to/Rondo.app}"
R="$APP/Contents/MacOS/Rondo"
E="$APP/Contents/Helpers/RondoEngines/bin"
F="$E/ffmpeg"
P="$E/ffprobe"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
T="$(mktemp -d /tmp/rondo-media-smoke.XXXXXX)"
trap 'rm -rf "$T"' EXIT
cd "$T"
mkdir out
"$F" -v error -f lavfi -i testsrc=size=160x96:rate=30 -t 1 -c:v libx264 -pix_fmt yuv420p -x264-params aud=1:repeat-headers=1:keyint=1 -f h264 camera.h264
"$F" -v error -f lavfi -i testsrc=size=160x96:rate=24 -t 1 -c:v libx265 -pix_fmt yuv420p -x265-params log-level=error -f hevc camera.h265
# Construct a synthetic DAV framing of genuine H.264 frames. No footage or proprietary recording.
python3 - <<'PY'
import re,struct,math
from pathlib import Path
src=Path('camera.h264').read_bytes()
starts=[m.start() for m in re.finditer(rb'\x00\x00\x00\x01\x09',src)]
assert len(starts)==30, len(starts)
out=bytearray()
for i,(a,b) in enumerate(zip(starts,starts[1:]+[len(src)])):
    payload=src[a:b]; ext=bytes([0x80,0,20,12,0x81,0,2,30])
    size=24+len(ext)+len(payload)+8
    date=(26<<26)|(12<<22)|(25<<17)
    out+=b'DHAV'+bytes([0xfd,0,0,0])+struct.pack('<IIIHBB',i,size,date,i*1000//30,len(ext),0)+ext+payload+b'dhav'+struct.pack('<I',size)
    # Synthetic 8 kHz mono PCM; audio chunk follows the corresponding video packet.
    samples=range(i*8000//30,(i+1)*8000//30)
    payload=b''.join(struct.pack('<h', int(3000*math.sin(2*math.pi*440*j/8000))) for j in samples)
    ext=bytes([0x83,1,0x0c,2])
    size=24+len(ext)+len(payload)+8
    out+=b'DHAV'+bytes([0xf0,0,0,0])+struct.pack('<IIIHBB',i,size,date,i*1000//30,len(ext),0)+ext+payload+b'dhav'+struct.pack('<I',size)
Path('camera.dav').write_bytes(out)
PY
/usr/bin/shasum -a 256 camera.h264 camera.h265 camera.dav > source.sha256
"$R" list camera.h264 | grep -q 'MP4'
"$R" convert --to mp4 camera.h264 camera.h265 camera.dav --out out
"$R" media-import --fps 15 camera.h264 --out out
python3 - "$P" <<'PY'
import json,sys,subprocess
from pathlib import Path
p=sys.argv[1]
def inspect(f): return json.loads(subprocess.check_output([p,'-v','error','-select_streams','v:0','-show_entries','stream=codec_name,avg_frame_rate,duration','-of','json',str(f)]))['streams'][0]
files=list(Path('out').glob('*.mp4'))
assert len(files)==4,files
for f in files:
    st=inspect(f)
    assert st['codec_name']=='h264', (f,st)
    assert .7 < float(st['duration']) < 2.2,(f,st)
override=next(f for f in files if 'video' in f.name)
assert abs(float(inspect(override)['duration'])-2)<.15,inspect(override)
PY
/usr/bin/shasum -a 256 -c source.sha256
"$P" -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 'out/camera (3).mp4' | grep -qx aac
"$F" -v error -f lavfi -i color=red:s=161x97:d=1 -frames:v 1 cover.png
"$F" -v error -f lavfi -i sine=frequency=440:duration=1.2 -c:a pcm_s16le sound.wav
"$R" run picture-audio-video cover.png sound.wav --out out
"$P" -v error -show_entries stream=codec_type -of csv=p=0 'out/sound video.mp4' | grep -q '^audio'
"$P" -v error -show_entries stream=codec_type -of csv=p=0 'out/sound video.mp4' | grep -q '^video'
# Malformed camera input must fail without leaving output or temp files.
printf garbage > broken.dav
if "$R" convert --to mp4 broken.dav --out out; then echo 'Expected malformed input refusal'; exit 1; fi
test -z "$(find out -name '.rondo-media-*' -o -name 'broken*')"
echo '✓ camera import, FPS override, picture+audio, malformed input cleanup'
# Optional engine capabilities: assert actual operations when the helper exists.
if [ -x "$E/ffmpeg-media" ]; then
  H="$E/ffmpeg-media"
  "$F" -v error -f lavfi -i 'color=red@0.25:s=160x96:r=10:d=0.5,format=rgba' -c:v qtrle alpha.mov
  "$R" convert --to hap alpha.mov --out out
  "$R" convert --to hap-alpha alpha.mov --out out
  "$R" convert --to hap-q alpha.mov --out out
  for variant in "HAP Hap1" "HAP Alpha Hap5" "HAP Q HapY"; do
    tag="${variant##* }"; name="${variant% *}"
    "$P" -v error -select_streams v:0 -show_entries stream=codec_tag_string -of csv=p=0 "out/alpha $name.mov" | grep -qx "$tag"
    "$H" -v error -i "out/alpha $name.mov" -f null -
  done
  # Prove nonopaque source survives HAP Alpha (decoded first-pixel alpha).
  "$H" -v error -i 'out/alpha HAP Alpha.mov' -vf format=rgba -frames:v 1 -f rawvideo decoded.rgba
  python3 - <<'PY'
from pathlib import Path
a=Path('decoded.rgba').read_bytes()[3]
assert 30 <= a <= 100,a
PY
  # Real PQ and HLG tags, 10-bit HEVC; SDR output must be independently decodable.
  for pair in 'pq smpte2084' 'hlg arib-std-b67'; do
    n="${pair% *}"; tr="${pair##* }"
    "$F" -v error -f lavfi -i testsrc2=size=160x96:rate=10 -t 0.6 -c:v libx265 -pix_fmt yuv420p10le -x265-params "log-level=error:colorprim=bt2020:transfer=$tr:colormatrix=bt2020nc:range=limited" -color_primaries bt2020 -color_trc "$tr" -colorspace bt2020nc -color_range tv "$n.mov"
    "$R" run hdr-sdr "$n.mov" --out out
    "$P" -v error -select_streams v:0 -show_entries stream=color_space,color_transfer,color_primaries -of csv=p=0 "out/$n SDR.mp4" | grep -qx 'bt709,bt709,bt709'
    "$F" -v error -i "out/$n SDR.mp4" -f null -
  done
  if "$R" run hdr-sdr 'out/sound video.mp4' --out out; then echo 'Expected SDR refusal'; exit 1; fi
  echo '✓ HAP/HAP Alpha/HAP Q codec tags, decoded alpha, PQ/HLG tone mapping'
else
  if "$R" list camera.h264 | grep -Eq 'HAP|HDR → SDR'; then echo 'Unavailable codecs visible'; exit 1; fi
  echo '✓ unavailable HAP/HDR operations hidden; optional codec tests not run'
fi
