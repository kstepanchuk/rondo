# Rondo Blood Windows 0.1.4 parity preview

Personal offline alpha for x64 Windows 10/11, .NET Framework 4.6.2+. Tested on real Windows 11 x64. No installer, administrative permissions or global PATH changes. Extract archive contents together, open Rondo.exe; close older Rondo versions from their tray first.
- Drag a local file, tap Shift for conversions, Ctrl for tools, Alt for actions, release over operation.
- If >8 operations, hover «Ещё» for 550 ms or scroll to the next page. In click mode, click «Ещё». Esc cancels; Ctrl+Alt+Space opens selected Explorer file (fallback Ctrl+Alt+R).
- Main ZIP is independent. Add the separate LibreOffice engine pack by extracting into the **same root** with the application's tools directory, then restart Rondo. The fully expanded local Downloads folder already includes Office.
- Files next to sources by default; originals never overwritten, collision names numbered. Incompatible, unsupported codecs/inputs give explicit error. Temporary outputs staged and published atomically.
- All tool executables are app-local; no downloads on runtime. Existing installed LibreOffice is detected only from its standard location if local engine absent.
- Private testing only: complete corresponding source, dependency licenses and distribution audit required before any public binary release. See THIRD-PARTY-NOTICES.md and bundle-tools.ps1.

## Durable queue and watch folders (0.1.4)

Select a regular local file in the existing radial wheel or ordinary window,
then choose its format. The app persists eligible one-file operations in the
queue before starting them. The tray menu **Очередь и папки…** shows processing,
attempts, failures, results, retry, retry stopped entries and cancellation.
A batch with several inputs is split into independent entries. Closing Rondo
while the queue is running is safe: a new launch recovers interrupted entries,
with fresh input checks. Completed inputs are not repeated. The wheel's gesture,
theme and format selection remain unchanged; repeat-last tracks successful
interactive conversions.

Use the second tab **Папки-наблюдатели** to select a conversion and a folder.
New or changed direct files are added after their size, file identity and
timestamps are unchanged for 2 seconds. Files already present when a new rule is
created form a persisted baseline; files arriving while Rondo is closed are
processed after restart. Results are saved in that folder's **Done** subfolder.
This subfolder, hidden staging folders and recorded outputs are excluded from
monitoring. Removing a rule stops new submissions; queued work remains visible.
The settling interval is a heuristic, not a guarantee that a writer will never
resume; the file's identity is checked again before and after the operation.

The queue uses an exclusive journal lock, atomically replaced and flushed JSON
in LocalAppData/Rondo/Queue-v1, and private per-attempt staging on the destination
volume. A durable manifest records the output identity before no-overwrite
File.Move. Recovery verifies that identity if a process died after the move.
Transient sharing/busy errors use backoff (2 and 8 seconds, maximum 3 attempts).
Invalid input, altered source, changed application/engine configuration,
missing tools and other permanent failures need explicit retry. The original
source version must still match. Cancellation prevents publication if processing
is still running; once publication starts it completes atomically. An orphaned
hidden stage from an abrupt process exit is never reused. Ordinary process
restart is supported; sudden storage failures and network filesystem semantics
are not guaranteed. Tested on local Windows 11 x64 storage.

**Scope:** 75 of the 80 registered single operations with the full verified
engine bundle can be journaled: only operations with one ordinary file output.
Folder-output operations (unpack ZIP/7z, split/explode PDF, PNG slides) and the
four multi-source batch operations remain immediate. Clipboard and other
interactive/file actions are not journaled. Missing/linked/nonregular sources
are not submitted. If an operation emits extra staged files, it fails rather
than publishing an incomplete result. A durable queue doesn't claim to add
unsupported codecs or Mac-only features.

**Build/test:** the existing Windows/build.ps1 now also compiles the queue test
harness and runs Windows/test-durable-queue.ps1 with fresh fixture directories,
including actual process exits before/after publication, actual Blood
conversions, malformed input failure, and watcher restart. Existing parity
engine tools are unchanged; use -SkipBundle to reuse the previously verified
portable tools directory. No live queue/watch settings are modified by tests.


## Implemented and exercised on Windows
| Mac baseline/selection | Windows 0.1.4 | Notes |
|---|---|---|
| CSV/JSON/YAML and SRT/VTT | 8 Blood transformations | UTF-8/32 MB limit, data safety |
| XLSX, CSV, JSON, YAML | Native first sheet conversion, JSON/YAML via Blood | No styles/formulas recalculation; XLSX values as strings, CSV formula-like text escaped |
| Video | MP4/H264, MOV/H264, WebM/VP9, GIF; MP3/WAV/M4A/FLAC/OGG extraction | FFmpeg 9.1; stream-specific errors if input lacks stream |
| New Filee video | HAP, HAP Alpha, HAP Q MOV, raw H264/HEVC import, HDR PQ/HLG→SDR, picture+audio→MP4 | HAP variants, raw streams and PQ synthetic fixture tested; no real Dahua DAV fixture. HLG not individually fixture-tested. |
| Video tools | 720p, rotation, compression, 9:16, ×2 speed, frame, mute, rewrap MP4, subtitle extraction | Rewrap/mute limited to MP4 compatible codecs; subtitle extraction needs existing track |
| Audio | MP3/WAV/M4A/FLAC/OGG, normalize, mono, ×2, 48 kHz WAV | No metadata/tag editor or transcription |
| Images | JPG/PNG/TIFF/GIF/BMP/WebP/AVIF, classic image→PDF | Still images; GIF first frame only; RAW/HEIC not supported here |
| Image tools | half size, rotate, flip, square, web-ready, strip EXIF, collage | No interactive crop/background removal/OCR/QR |
| Docs | DOCX/ODT/RTF/TXT/HTML/Markdown/EPUB via sandboxed Pandoc | Text-based conversion; formatting not guaranteed; input format support is Pandoc-specific |
| Office | DOC/DOCX/PPT/PPTX/XLS/XLSX/ODT/ODS/ODP/CSV→PDF, legacy DOC↔targets, XLS/ODS→CSV/XLSX, Markdown→PDF, slides→PNG | Requires optional bundled LibreOffice. Fresh isolated profile, macro security very high. Test only trusted documents. Legacy/slide fixtures not exhaustive. |
| PDF | text, first/all pages PNG, rotation, lossless stream compression, split pages, merge PDF/images | Poppler/qpdf; no password UI, scan cleaning, page range editor, watermark, page numbering, PDF-to-editable Office |
| Archive | ZIP & 7z create/extract; ZIP all | Conservative path/bomb limits, no automatic password entry; neither RAR/TAR nor symlink restore |
| Batch | ZIP all, merge PDF, collage, picture + audio | No multi-media concat yet |
| Other | SHA256, details, UTF8 validation, UTF8/UTF16 BOM→UTF8, copy file path, open parent | No native Mac folder workflows |
| Not yet ported | interactive editors, Resolve/Arena deck, clipboard/external file promises, phone share, OCR, full e-book formats, HEIC/RAW, advanced documents | Joint Mac/Windows development continues; **not full parity**. |

## Building
Use PowerShell 7 and Windows SDK for the test scripts. The public thin build is `build.ps1 -Thin -BloodExe <path>` in a fresh directory, followed by `installer/build-installer.ps1`; optional-engine parity tests are skipped explicitly.
Run build.ps1 with Blood 0.0.30; default builds five pinned core tools (7-Zip required on build machine only). Optional -WithOffice downloads signed official MSI and extracts an administrative image (not an install). -SkipBundle reuses already prepared app-private tools. -RuntimeDll accepts Microsoft-signed redistributable DLL if desired.
Rondo.Tests.exe, Rondo.ParityTests.exe, Rondo.exe --smoke-test test entrypoints. Tests synthesize test patterns, not user media. --render-file-menu <PNG> <path> renders menu offscreen for visual inspection.

## Windows icon and package notices

The embedded Rondo.ico is generated from the canonical macOS art in docs/icon.png; run make-icon.py with Pillow only if the artwork changes. The compiler embeds the icon resource, and the tray and windows load that associated icon. The build verifies Rondo, Sweetch and Blood notices, Unicode license, and the pinned package.lock. If the Blood executable is installed separately from its matching notices, supply -BloodNoticesDir with the exact installed release notices directory. Never redistribute private test engine bundles without the corresponding license audit.

## Windows long paths

Rondo.exe embeds an asInvoker, Windows-compatible manifest with longPathAware,
and its adjacent Rondo.exe.config opts out of legacy .NET path handling and
long-path blocking (.NET Framework 4.6.2+; Windows 10 version 1607+). Keep the
configuration next to the executable. The installer and build place the
same config in the payload, and test executables use the same switches.
Rondo does not alter HKLM LongPathsEnabled or any global system policy.
Windows policy, filesystem limits (individual path segments, network shares),
the Blood subprocess and other external tools may still reject long paths.
Use a shorter path if an external engine cannot open a long filename.
Full public binaries remain engine-free, and the optional engines are separate.