# macOS preview QA

These tests use generated files under a new temporary directory. They do not
read the user's media or live settings. No tests invoke live Finder, clipboard,
AirDrop, Share Picker, Terminal, or a real Resolume deck. The local HTTP tests
use only loopback and disposable fixture files.

## Signed artifact and full compatibility

For a downloaded preview, verify its published SHA-256, run hdiutil verify,
mount it read-only, run codesign --verify --deep --strict on the app, and
run scripts/audit-macos-compat.py with --target 15.0 before unmounting.
This checks deployment targets and integrity, but not runtime behavior on an
actual macOS 15 machine.

## Functional test suite

Run these against the actual staged app:

    scripts/test-blood-preview.sh "/path/to/Rondo Blood Preview.app"
    scripts/test-bundled-engines.sh "/path/to/Rondo Blood Preview.app"
    scripts/test-media-extras.sh "/path/to/Rondo Blood Preview.app"
    scripts/test-durable-queue.sh "/path/to/Rondo Blood Preview.app/Contents/MacOS/Rondo"

Then run a representative-input matrix through the same public CLI catalog
as the wheel. The generated JSON report records each source-kind / operation
pair with explicit PASS/FAIL/SKIP and reason. A PASS requires an actual output
and independently checked file format/codec/container, not just registration.

    python3 scripts/qa-macos-catalog.py --app "/path/to/Rondo Blood Preview.app" --report-dir /tmp/new-rondo-qa

The command produces raw fixture logs and real synthetic DNG, PDF, Office,
video, archive and other test files. For follow-up on new source builds, reuse
the generated fixtures:

    python3 scripts/qa-macos-core.py --binary "/path/to/App.app/Contents/MacOS/Rondo" --fixture-root /tmp/new-rondo-qa
    python3 scripts/qa-macos-loopback.py --binary "/path/to/App.app/Contents/MacOS/Rondo" --fixture-root /tmp/new-rondo-qa

The direct QA entry points expose complete operation metadata including
interactive actions, and verify core functions without opening the editing
dialog or replacing the user's clipboard. They draw wheels offscreen,
check hit-testing and multi-page reachability, and test image/PDF OCR and QR,
RAW metadata, crop/resize/mosaic, trim, tags, PDF page range/watermark,
image/video/audio presets, move collision protection, icon and reset,
Live Photo extraction, and invalid input/archive rejection. The loopback
suite verifies actual HTTP download token/bytes and a mock Arena request sequence.

UI interactions such as dragging from Finder, global hotkey, permission
prompts, Share Picker, AirDrop, Shelf, and opening Finder/Terminal are not
certified by offscreen/CLI tests. Speech recognition requires a live user
permission and offline language model. Resolume interoperability and actual
device playback remain separate manual tests. All tests are local; no
publishing or credentials are required.
