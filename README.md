<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Rondo icon">
</p>

<h1 align="center">Rondo · Blood Preview</h1>

<p align="center">
  <b>A radial-menu file converter for macOS and Windows.</b><br>
  Drag a file, use a modifier key, then drop it on the operation you want.
</p>

<p align="center">
  <a href="https://github.com/kstepanchuk/rondo/releases"><img src="https://img.shields.io/badge/channel-Blood%20preview-E5292F" alt="Blood preview releases"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20ARM64-1f1f22?logo=apple" alt="macOS 15+ Apple Silicon">
  <img src="https://img.shields.io/badge/Windows-10%2F11%20x64-2178F2?logo=windows" alt="Windows 10/11 x64 target">
  <img src="https://img.shields.io/badge/Blood-0.0.30-E5292F" alt="Blood 0.0.30">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-555" alt="MIT"></a>
</p>

<p align="center">
  <b>English</b> · <a href="README.ru.md">Русский</a><br>
  <a href="#install"><b>Install</b></a> · <a href="#how-it-works"><b>Controls</b></a> · <a href="#features"><b>Features</b></a> · <a href="#build-from-source"><b>Build</b></a>
</p>

<p align="center">
  <img src="docs/menu-dark-en.png" width="46%" alt="macOS wheel in dark red and black theme">
  &nbsp;
  <img src="docs/menu-light-en.png" width="46%" alt="macOS wheel in light white and blue theme">
</p>
<p align="center"><sub>macOS wheel. Windows uses the same three-ring interaction and its own native interface.</sub></p>

<table>
  <tr>
    <td width="33%" valign="top"><b>🎯 At your cursor</b><br>Three wheels show the operations relevant to your selection.</td>
    <td width="33%" valign="top"><b>🔒 Local conversion</b><br>Processing runs on your computer. New outputs preserve the originals.</td>
    <td width="33%" valign="top"><b>🩸 Shared Blood core</b><br>Eight text/data conversions now use one native engine on both systems.</td>
  </tr>
</table>

> [!IMPORTANT]
> This is the experimental branch, not the stable release. The macOS preview targets Apple Silicon with macOS 15 or later; the Windows preview targets Windows 10/11 x64 and was tested on Windows 11. The native front ends and some operations differ. Stable releases, the stable Homebrew cask and their updater are unchanged. Preview builds do not use the stable update channel.

## Install

Choose the **Blood preview** prerelease in [GitHub Releases](https://github.com/kstepanchuk/rondo/releases), not the latest stable Rondo. Look for the platform-specific installer among the prerelease assets:

| Platform | Installer | Requirements |
|---|---|---|
| macOS | [Rondo-Blood-0.3.0-alpha.5.dmg](https://github.com/kstepanchuk/rondo/releases/download/blood-preview-0.3.0-alpha.5/Rondo-Blood-0.3.0-alpha.5.dmg) | macOS 15+, Apple Silicon |
| Windows | [Rondo-Blood-0.1.6-preview-win-x64-Setup.exe](https://github.com/kstepanchuk/rondo/releases/download/blood-preview-0.3.0-alpha.5/Rondo-Blood-0.1.6-preview-win-x64-Setup.exe) | Windows 10/11 x64, .NET Framework 4.6.2+ and Microsoft [Visual C++ x64 Redistributable](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist) if missing |

Both installers are attached to the [alpha.5 prerelease](https://github.com/kstepanchuk/rondo/releases/tag/blood-preview-0.3.0-alpha.5); alternatively, [build locally from source](#build-from-source). Verify the accompanying SHA-256 checksum first. On macOS, mount the DMG and drag **Rondo Blood Preview** into Applications. On Windows, run the matching setup and follow its instructions. Preview binaries may be ad-hoc signed or unsigned; macOS notarization and Windows signing are not implied. Only proceed with the exact artifact from the project's release that you intended to install.

Close the previous Rondo process before launching the preview. It lives in the menu bar or Windows notification area and has its own global modifier gesture. Keep only one running version at a time.

### Built in vs. optional engines

The public preview installer contains the Rondo application and the compiled Blood core. It does **not** redistribute the full third-party converter suite. Extra engines are optional and obtained separately from their upstream releases with verification. An operation is available only when its required engine and input format are supported.

| Engine | Adds |
|---|---|
| Blood 0.0.30 (included) | CSV/JSON/YAML and SRT/VTT conversions |
| Native system facilities / built-in converters (included or OS-provided) | Basic images, data sheets, ZIP, metadata and local file operations; additional PDF and image features on macOS |
| FFmpeg / FFprobe | Video and audio conversion, extraction, compression, HAP where supported, HDR → SDR where supported |
| Pandoc | Additional document, Markdown and EPUB conversion |
| LibreOffice | Word, spreadsheet and presentation conversion, including PDF |
| 7-Zip | 7z archive operations |
| WebP / calibre (macOS) | WebP encoding and additional e-book formats |
| Poppler / qpdf (Windows) | PDF text, rendering, splitting, merging and page tools |

On macOS, installed engines are discoverable by Rondo; for example, Homebrew can install `ffmpeg`, `pandoc`, `sevenzip` and `webp`, and LibreOffice/calibre have their own official installers. For HAP/HDR on Mac, install the optional `ffmpeg-full` Homebrew formula if available for your OS. On Windows, open **Engine and setup guide** from the Start menu or tray. It explains the optional pinned package downloader and manual setup; see [Windows build instructions](Windows/README.md). Restart Rondo after changing engines. Full portable bundles built locally for development are not public release assets; see [the redistribution gate](docs/RELEASE-CHECKLIST.md).

## How it works

| Wheel | macOS: hold during drag | Windows: tap during drag |
|---|---|---|
| 🔄 Convert | <kbd>⇧ Shift</kbd> | <kbd>Shift</kbd> |
| 🛠 Tools | <kbd>⌃ Control</kbd> | <kbd>Ctrl</kbd> |
| ⚡️ Actions | <kbd>⌥ Option</kbd> | <kbd>Alt</kbd> |

1. Start dragging a file or a selection. On **macOS**, hold the corresponding key; on **Windows**, briefly press and release it.
2. The wheel appears near the pointer. Change rings with another modifier. When the current page is full, use the **More** sector or scroll.
3. Drop the files onto a sector. The centre cancels; <kbd>Esc</kbd> closes the wheel. Windows also supports clicking a sector in the keyboard-invoked menu.

**Keyboard:** macOS Finder <kbd>⌃⌥Space</kbd>; Windows Explorer <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>Space</kbd> (fallback <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>R</kbd> if occupied). The native settings show the available shortcut.

**Queues and watch folders:** supported one-file operations are recorded before execution. Inspect progress, retry a failed job or cancel queued work from the queue interface. New/changed files in watched folders are queued after a settling period; the output subfolder is excluded from further processing. Restart recovery checks input and published-output identities. This is not a guarantee against storage failure or indefinitely resumed writes. Interactive, multi-output and some batch actions remain immediate; see [queue semantics](docs/durable-queue.md) and [Windows details](Windows/README.md).

Mac includes Finder Services, Shortcuts, Spotlight actions and a terminal CLI. Windows includes Explorer selection, the notification-area menu and an ordinary file selection window.

## Features

### Shared core and familiar workflows

- **Blood data and subtitle engine:** CSV ↔ JSON, CSV ↔ YAML, JSON ↔ YAML, SRT ↔ VTT; malformed inputs are rejected rather than leaving a partly written result. The initial core is deliberately limited to supported UTF-8 data (up to 32 MiB); native fallback/sheet support differs between platforms. YAML is an intentionally limited JSON-compatible data format, not a general YAML document round-trip; do not rely on anchors, aliases, tags, duplicate keys or non-string mapping keys.
- **Files:** uniquely named results, ZIP creation, SHA-256, file details, text encoding tools, PDF/image conversions as supported by each system.
- **Queue:** durable jobs and direct watch folders, bounded retry for transient failures, safe restart recovery, no repeated publication of an already committed result.
- **Themes:** dark red/black, light white/blue, or system appearance. Windows and macOS have independent native UI implementations.

### Formats and tools by platform

| Family | macOS | Windows |
|---|---|---|
| Images | JPG, PNG, HEIC, TIFF, GIF, PDF, RAW, and WebP/AVIF where supported; crop, resize, OCR, QR, background tools | JPG, PNG, TIFF, GIF, BMP, PDF, WebP/AVIF with FFmpeg; rotate, flip, resize, square, collage, metadata stripping |
| Video/audio | MP4, MOV, WebM, GIF, audio formats; crop/trim, fit-to-size, tags, extraction and presets | MP4, MOV, WebM, GIF, MP3/WAV/M4A/FLAC/OGG; 720p, rotation, compression, 9:16, speed, mute, audio normalization |
| New media tools | HAP, HAP Alpha, HAP Q MOV, raw H264/HEVC/DAV import, HDR → SDR and picture+audio → MP4, with required FFmpeg capabilities | HAP variants, raw H264/HEVC, DAV demux support, HDR → SDR and picture+audio → MP4 with appropriate FFmpeg build |
| Documents and tables | Native data conversion, Office/LibreOffice, Pandoc, additional e-books via calibre | First-sheet XLSX/CSV/JSON/YAML, Pandoc and LibreOffice where available |
| PDF | Text/OCR, PNG pages, split, merge, rotate, compression, page selection, watermark and numbering | With Poppler/qpdf: text, PNG pages, split, merge, rotation and stream compression |
| Archive and actions | ZIP, archive tools, local sharing/AirDrop, Shelf, custom folder icons, Finder and Terminal integration | ZIP/7z with optional engine, batch ZIP, copy path, open parent folder and file metadata |

The full Windows development configuration registered 80 per-file operations and four group operations at 0.1.4 before later installer work; 75 single-file operations were eligible for its durable queue. Available actions depend on installed engines and file type. Windows does not yet have every Mac-only feature, including RAW/HEIC, OCR/QR, interactive crop/trim, AirDrop, Shortcuts, macOS folder and Arena integration; see the [detailed parity matrix](Windows/README.md). No real Dahua recorder or Resolume interoperability is claimed from synthetic fixtures. HDR/HAP require appropriate FFmpeg filters/encoders; unsupported files produce a clear error.

## Privacy & safety

- Conversion is local; Rondo does not send files to a cloud conversion service. External engine downloads and explicit sharing actions may use network connections. Mac phone sharing serves the selected files over tokenized, unencrypted HTTP. Use a trusted LAN only; never expose or port-forward it to the Internet, and close the share when finished.
- Originals are preserved by default. Existing names receive suffixes; durable operations use staged, no-overwrite publication. Some user-selected file actions (such as Move) intentionally change file locations.
- FFmpeg and Pandoc use restricted processing options where applicable; archive extraction validates paths and rejects unsafe members. These measures are not a complete sandbox. Use trusted versions of external tools and trusted input, particularly Office documents.
- Preview auto-updates are disabled on macOS. No stable cask upgrade is required. Windows global gesture handling watches modifier taps and drag state; it does not store ordinary keystrokes in its queue or settings.

## Build from source

Clone/check out `experimental/blood-prerelease`, install the pinned [Blood 0.0.30 toolchain](https://github.com/anomalyco/blood/releases/tag/v0.0.30), and retain the committed Blood package lock. The preview does not require the compiler on a user machine once built.

**macOS:** Xcode command line tools and Apple Silicon:

```bash
./scripts/build-blood-preview.sh 0.3.0-alpha.5
./scripts/test-blood-preview.sh 'dist-blood/0.3.0-alpha.5/Rondo Blood Preview.app'
```

Additional local engine/QA recipes are in [Bundled engines](docs/BUNDLED-ENGINES.md), [Media extras](docs/MEDIA-EXTRAS.md) and [macOS QA](docs/MACOS-QA.md). The Sequoia bottle recipe retains the genuine macOS deployment targets; no modification of binary headers is used to fake compatibility.

**Windows:** use Blood 0.0.30, the matching Windows SDK/MSVC/LLVM tools, and PowerShell. For full **private local testing**, prepare verified engines with `Windows/bundle-tools.ps1`, or run `Windows/build.ps1 -BloodExe 'C:\path\to\blood.exe' -WithOffice` to download/build/test the local bundle. For a public app/Blood-only build, use `Windows/build.ps1 -Thin -BloodExe ...` in a fresh output directory and the allowlisted installer recipe. `-SkipBundle` only reuses existing local engines. Windows long paths require compatible OS policy and filesystem/engine support; Rondo does not change global policy. See [Windows instructions](Windows/README.md) for engine options and test commands.

The release process is documented in [Release checklist](docs/RELEASE-CHECKLIST.md). It distinguishes local complete bundles from the public app/core-only installer. Do not tag this experimental channel with `v*`: that triggers the existing stable Mac release workflow.

## Testing & reporting issues

Development QA for the full local alpha.4 configuration: macOS recorded 189 representative catalogue cases, 24 core checks and two loopback checks passing. Across the catalogue, 121 of 128 operation IDs had CLI/core/mock evidence; seven manual actions remain. The signed Mac test DMG had 621 runtime binaries pass static macOS 15 compatibility checks. Windows recorded 80/80 single-file and 4/4 group-operation fixture tests passing, plus queue and watch-folder regression tests (75 single-file operations eligible for the durable queue). These counts describe the full local test bundles, not the public app/core-only installer or all possible engine/input combinations. Windows 10 and actual macOS 15 runtime compatibility remain to be tested on those systems; Windows 11 was tested. Send a reproducible fixture or operation ID, OS version, preview version and error text to [GitHub Issues](https://github.com/kstepanchuk/rondo/issues). Avoid submitting private files or credentials.

## Credits & license

Inspired by [Sweetch](https://github.com/krllmrzv/Sweetch) (@mmmorozov), [Filee](https://github.com/KnifeLemon/Filee) and [Tangerine](https://tangerineformac.com). Windows radial geometry adapts the MIT-licensed Sweetch layout, with [attribution and license](Windows/THIRD-PARTY-NOTICES.md). Rondo is distributed under [MIT](LICENSE). The [Blood core](docs/BLOOD-PREVIEW.md) is pinned to 0.0.30; additional engine components retain their own licenses. Contributions are welcome: [CONTRIBUTING.md](CONTRIBUTING.md).
