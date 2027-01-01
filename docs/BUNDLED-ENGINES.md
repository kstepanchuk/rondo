# Experimental portable engines (private testing only)

The existing macOS app and stable release are unchanged by default. An
experimental bundle can ship the seven external executable entry points Rondo
uses: `ffmpeg`, `ffprobe`, `pandoc`, `7zz`, `cwebp`, `ebook-convert`, `soffice`.
The first five are copied together with their complete Mach-O link dependency
closure and relocated under `Contents/Helpers/RondoEngines/{bin,lib}`. `7z`
resolves to `7zz`, so it needs no separate runtime. LibreOffice and calibre
are retained as complete, originally signed nested vendor apps, including
resources and plug-ins; copying just their executable would not work. System
frameworks and system CLI utilities (`sips`, `textutil`, `ditto`, `zip`,
`bsdtar`, `osascript`, etc.) remain OS-provided. Microsoft Office and Keynote
remain optional native integrations; their proprietary binaries are not copied.

## Build and verification

Use a clean Rondo arm64 `.app`, the desired architecture's Homebrew formulas
(from trusted bottle/source builds), and the upstream arm64-compatible DMGs
pinned in `scripts/bundle-engines.py`. Download from the exact URLs declared
there; the script checks SHA-256 before mounting, then checks the vendor
signature before and after copying. The app copies only from read-only mounts,
never installs components globally, and signs the relocated Mach-O CLI objects
ad hoc. Build and package the Blood experimental app first as usual, then:

```sh
python3 scripts/bundle-engines.py --app dist/Rondo.app --local-only \
  --libreoffice-dmg /path/to/LibreOffice.dmg \
  --calibre-dmg /path/to/calibre.dmg
# Re-sign the containing app *after* adding engines; do not --deep --force
# re-sign vendor apps, since that would replace their upstream signatures.
codesign --force --options runtime --entitlements Resources/Rondo.entitlements --sign - dist/Rondo.app
codesign --verify --deep --strict dist/Rondo.app
scripts/test-bundled-engines.sh dist/Rondo.app
```

The bundled `Contents/Resources/RondoEngineProvenance/manifest.json` documents exact file hashes, originating tool
versions, recipe/receipt hashes, and the maximum observed minimum macOS
version (Mach-O CLI executables/libraries and vendor app entry points/Info.plist).
Set the experimental app's `LSMinimumSystemVersion` to at least that value.
**Do not claim macOS 15 compatibility** simply because Blood supports it; the
current local Homebrew toolchain on macOS 27 has binaries compiled for 27.0.
A build intended for older macOS needs corresponding compatible engines.

Portable Rondo chooses its bundled engine paths before all host paths, and
never silently substitutes a host executable for a missing managed tool.
The portable build selects its bundled LibreOffice in Auto mode; an explicit
Office selection still prefers available Office/Keynote apps.
An intentionally incomplete development bundle requires explicit
`--allow-missing-apps`; the full smoke test rejects it. A normal app without
an engine manifest keeps using installed tools as before.

## Redistribution gate

These artifacts are **private local tests only**, not distributable release
assets. FFmpeg here is GPL-3.0-or-later (includes GPL x264/x265); pandoc is
GPL-2.0-or-later, 7-Zip includes LGPL/other licenses, calibre is GPL and
LibreOffice has MPL plus numerous third-party components. Homebrew recipes,
installation receipts, available notices and SBOMs are copied per formula into `Contents/Resources/RondoEngineProvenance/licenses` for
reproducibility; these do **not** substitute for complete corresponding source
or rights to redistribute the actual binaries. Do not upload a DMG built by
this script or tag it as a GitHub Release. Before public distribution, audit
all versions, supply complete matching corresponding source and any required
patches, build scripts, build instructions, relinking materials and notices,
including statically linked components of pandoc and app vendor components.
Check every license and applicable restriction (including 7-Zip unRAR code)
and host the required source with the binaries under the chosen compliant
release process. Keep upstream apps' original notices/signatures intact.
No external/public release workflow is modified by this implementation.
