# Rondo Blood Preview

This is an experimental, separately installed Apple Silicon version of Rondo.
It is **not** a full rewrite: the native menu, drag-and-drop, AppKit/SwiftUI,
Shortcuts and macOS frameworks remain in Swift. The first Blood module is a
compiled native executable. Rondo invokes the bundled executable directly,
never a helper discovered on PATH. The application does not need the Blood
compiler installed on the user's Mac to run.

## Migrated to Blood 0.0.30

- CSV/TSV ↔ JSON, CSV/TSV → YAML and YAML → CSV.
- JSON ↔ YAML using the pinned upstream CSV and YAML parsers.
- SRT ↔ VTT subtitle conversions.

All eight routes are used through Rondo's existing menu and CLI. Rondo still
chooses a collision-free output name and writes atomically. Legacy-encoded or
oversized inputs (over 32 MiB), JSONL, XLSX and other formats are currently
handled by Swift, as in the stable app. The experimental YAML engine is limited to plain JSON-compatible data; it is not a general YAML round-tripper. It rejects
aliases, ambiguous/duplicate keys and nonfinite numbers instead of silently
converting them to invalid JSON. Malformed input does not write an output.

## Build and test

Install Blood 0.0.30 and Xcode command line tools. The signed compiler helper
has a minimum of macOS 15 (ARM64). The preview's name, app identifier and
preferences are distinct from the stable app; auto-updates are disabled.
Run one instance at a time to avoid overlapping global drag monitors.

```bash
./scripts/build-blood-preview.sh 0.3.0-alpha.1
./scripts/test-blood-preview.sh 'dist-blood/0.3.0-alpha.1/Rondo Blood Preview.app'
```

Optional: build a private standalone preview including every supported
external executable. See [BUNDLED-ENGINES.md](BUNDLED-ENGINES.md) for audited
inputs, provenance, smoke tests and mandatory redistribution gate.

```bash
RONDO_PYTHON=python3.13 RONDO_BUNDLE_ENGINES=1 ./scripts/build-blood-preview.sh 0.3.0-alpha.2 \
  --cellar "$TMPDIR/rondo-sequoia-cellar" --max-macos 15.0 --libreoffice-dmg /path/to/LibreOffice.dmg --calibre-dmg /path/to/calibre.dmg
```

The default deployment target is macOS 15 Sequoia, Apple Silicon.
The first local alpha used 27.2 Homebrew engines; those cannot be used for a
15.0 build. The build checks every nested ARM64 runtime Mach-O load command
and refuses a higher minimum instead of changing version metadata. Static
verification does not substitute for testing on a real macOS 15 machine. The local bundle is
ad-hoc signed, not notarized. Do not publish the private local build as a
GitHub release. Public distribution requires the exact license/source audit
listed in the bundling document. No stable release tag or workflow is changed.

## Windows x64 preview

The same `BloodCore` package builds natively on Windows 10/11 x64.
The native WinForms interface now has the three radial modes with tap
modifier gestures, media/image/PDF/document converters with optional
engines, and durable queue/watch folders. Windows 11 was tested; the
feature sets are not identical. See [Windows details](../Windows/README.md)
and the [main experimental README](../README.md) for install, parity and
test results. Both front ends are experimental; no stable release is replaced.

The public app/Blood-only installers omit the complete third-party engine
bundle; engines are obtained separately. Full portable packages built
for local testing remain private until their redistribution obligations
are addressed. See [release checklist](RELEASE-CHECKLIST.md).

## Public thin macOS DMG

Public distribution intentionally excludes the optional vendor engines whose
corresponding-source redistribution obligations are not yet cleared. This
styled DMG includes the Rondo/Blood MIT notices, exact package lock, native
app icon, a separate app name and a bilingual local Getting Started guide.
macOS 15+ Apple Silicon only. Use existing compatible engines or install
the optional engines through their official Homebrew formulas/casks as needed.

    RONDO_PUBLIC_PREVIEW=1 RONDO_DMG_LAYOUT_PYTHON=python3.13 \
      ./scripts/build-blood-preview.sh 0.3.0-alpha.5

The DMG layout uses hash-pinned ds-store/mac-alias as build-only Python
dependencies (not embedded). Optionally set RONDO_DMG_LAYOUT_DEPS to an
isolated directory installed from scripts/dmg-layout-requirements.txt.
The public-preview flag rejects every request to bundle local vendor engines.
The ordinary experimental build and private portable build retain their
existing workflows. Public DMGs are not notarized; use macOS's normal verified
app-opening flow, never a global Gatekeeper bypass.
