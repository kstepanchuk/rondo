# Reference and attribution

Rondo's Windows radial UI is inspired by the interaction and appearance of [Sweetch](https://github.com/krllmrzv/Sweetch), source revision 300ea06. The constant-width gaps, rounded ring-sector geometry and centered slice layout adapt the algorithm in `src/Sweetch.App/Wheel/WheelWindow.cs`. Copyright (c) 2026 Metamorfolog and (c) 2026 mmmorozov (Sweetch modifications); MIT, see LICENSE-Sweetch.txt. The Rondo Windows implementation remains separate; no Sweetch branding, installer, external-service integration or backend is embedded.

## Windows engine bundle — private test only, January 1 2027

Verified package digests are pinned in bundle-tools.ps1. Runtime engine binary origin:
- FFmpeg 9.1 full Gyan.dev build (GPL), https://github.com/GyanD/codexffmpeg/releases/tag/9.1 ; https://ffmpeg.org/ . Upstream LICENSE included. Full build includes third-party codecs; complete corresponding source and license obligations need release audit.
- Pandoc 3.15 (GPL-2.0-or-later), https://github.com/jgm/pandoc/releases/tag/3.15 . COPYING/COPYRIGHT/MANUAL included.
- 7-Zip extra 26.07 x64 (LGPL + additional restrictions on some components), https://github.com/ip7z/7zip/releases/tag/26.07 . License and readme included.
- Poppler 26.09.0-0 Windows binary pack (GPL and transitive dependencies), https://github.com/oschwartz10612/poppler-windows/releases/tag/v26.09.0-0 ; https://poppler.freedesktop.org/ . Bundled binaries from the verified release; audit third-party licenses and source for redistribution.
- qpdf 12.4.4 (Apache-2.0), https://github.com/qpdf/qpdf/releases/tag/v12.4.4 . Included upstream documentation licenses.
- Optional LibreOffice 26.8.4 The Document Foundation (MPL 2.0 / other specified licenses), https://download.documentfoundation.org/libreoffice/stable/26.8.4/win/x86_64/ . Valid Authenticode signature and official SHA256, extracted administrative image; included license, notices and all runtime files (no staging MSI).
- Microsoft Visual C++ Redistributable runtime vcruntime140.dll (Microsoft redistributable license; Microsoft-signed DLL copied from previously verified Blood runtime).
No public redistribution is authorized or claimed. Before publishing, verify all dependencies' current license terms, provide complete corresponding sources where required, include ALL transitive notices and verify security vulnerabilities. Source code here is not a replacement for required engine source.
