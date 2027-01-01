# Extra media actions (experimental macOS preview)

- **MP4** converts raw .h264, .264, .avc, .h265, .265, .hevc and Dahua .dav recordings to playable H.264/AAC MP4. Raw streams have no reliable wall-clock timing; FFmpeg uses available stream timing or its fallback (25 fps). Use rondo media-import --fps 30 recording.h264 to override raw input timing. DAV container timestamps are preserved rather than overridden. Camera files without an audio stream remain silent; the program does not invent an audio track.
- **HAP**, **HAP Alpha**, **HAP Q** convert to MOV for live visuals; HAP Alpha keeps source alpha. Dimensions not divisible by four are padded instead of resampled. HAP/HAP Q do not preserve alpha. Large outputs are normal for these codecs. The original source is preserved.
- **HDR → SDR** converts valid PQ (HDR10/ST 2084) or HLG material using linear-light Hable tone mapping and BT.709 output tags; it refuses SDR, unknown or incomplete HDR metadata rather than blindly relabeling it. Dolby Vision dynamic metadata and unusual transfer/colour formats are not independently validated.
- Drop exactly one image and one audio file on the **Tools** wheel for **Picture + audio → video**. The resulting H.264/AAC MP4 is limited to 1920×1080 without upscaling, preserving its aspect and fitting the audio duration.

The additional HAP/HDR operations are shown only when the required encoders/
filters exist. The main FFmpeg continues to serve all ordinary operations.
The preview's regular FFmpeg 8.0.1 Sequoia bottle lacks both Snappy-backed HAP
encoding and zscale. To obtain these capabilities without changing that binary,
build a separate local-only helper:

    RONDO_MEDIA_PYTHON=/opt/homebrew/bin/python3.13 \
      scripts/build-media-helper.sh /tmp/rondo-media-helper/ffmpeg-media

This recipe uses hash-pinned upstream FFmpeg 8.0.1 and Sequoia static archives for
Snappy 1.2.2, zimg 3.0.6 and x264 r3222. It builds for ARM64 macOS 15.0 with
only system dylib dependencies and disabled network protocols. Python 3.12+
and Xcode command line tools are build-only requirements. It leaves global
Homebrew untouched. The local binary and adjacent .provenance directory are
not a complete corresponding-source package and must not be publicly
redistributed until the GPL source/patch/build/license audit is complete.

For an explicitly authorized **local preview only**, set
RONDO_BUNDLE_ENGINES=1 and RONDO_MEDIA_HELPER=/tmp/rondo-media-helper/ffmpeg-media
when invoking scripts/build-blood-preview.sh. The packaging stage validates the
signed helper, SHA256, macOS target and required codecs, copies it separately
with provenance, and adds it to the manifest before the existing final audit
and outer app signing. It runs the functional tests automatically. To register
the helper in a complete staged app directly:

    python3 scripts/register-media-helper.py --app /path/to/Rondo.app --helper /tmp/rondo-media-helper/ffmpeg-media --target 15.0

After re-signing the outer app, run the functional tests:

    scripts/test-media-extras.sh /path/to/Rondo.app

Tests generate their own H.264, H.265, synthetic DAV, images, audio and PQ/HLG
fixtures. They check playable codecs, raw FPS override, HAP FourCC and decoded
opacity, BT.709 output tags, malformed input cleanup and SDR refusal. The test
runs the same operation catalog through the Rondo CLI with Homebrew excluded
from PATH. It does not certify playback in Resolume or on a real recorder, nor
a macOS 15 device; test those with authorized local footage when available.
