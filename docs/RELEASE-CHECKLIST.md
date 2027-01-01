# Blood preview: source release and binary redistribution gate

**Release status:** Source-only experimental prerelease. The full portable macOS and Windows builds assembled for local testing are not public release assets. This engineering checklist is not a legal opinion or a security certification. Recheck it against the exact release commit and artifacts.

## Publishing the source-only prerelease

- Keep `main` and its stable release channel unchanged. Review the intended experimental commit, complete tests, and scan the tracked tree **and all newly reachable commits/blobs** for credentials, personal information, build paths and accidental binary payloads. The initial review at `7a67d50` found no matches in targeted credential/path scans of 101 tracked files and 101 newly reachable source blobs; this does not prove that all secrets or vulnerabilities are absent. Review anything added later.
- Include Rondo's [MIT license](../LICENSE), the [Sweetch MIT copyright and license](../Windows/LICENSE-Sweetch.txt), [Windows attribution](../Windows/THIRD-PARTY-NOTICES.md), the Blood lockfile and reproducible local build recipes. No test fixtures from personal files, generated executables, DMGs, installers, third-party application trees, package caches, source downloads, local logs or private manifests belong in Git.
- Use a tag **without a `v` prefix**, for example `blood-preview-0.3.0-alpha.4`. The existing stable release workflow automatically publishes a DMG for `v*` tags. Do not trigger it. A maintainer can create an annotated, uniquely named tag at the reviewed commit, push that tag explicitly, then create a GitHub **prerelease** with **no binary assets**. The GitHub-generated source ZIP/tarball is sufficient. Verify the release is marked prerelease and does not become the latest stable release.
- Describe macOS (Swift/AppKit with Blood native core) and Windows (WinForms with the same Blood core, separate implementations for platform features) honestly. They are experimental, not feature-identical. Local binaries are ad-hoc signed/unsigned where applicable; static macOS deployment-target checks and Windows 11 tests are not certification for every supported OS and device.

## Build locally from reviewed source

Install the exact [Blood v0.0.30](https://github.com/anomalyco/blood/releases/tag/v0.0.30) toolchain for your platform and use the committed [lockfile](../BloodCore/package.lock) (first-party `csv` and `yaml`, version 0.1.0, repository commit `c28f09053cb2fdabfd3bd6ee6aa8222ad3614309`, content hashes pinned). Keep build caches private. The public source archive contains code and recipes, **not** prebuilt external engines. Pinning inputs does not by itself guarantee bit-for-bit reproducible binaries.

### macOS (Apple Silicon, target macOS 15)

- Use Xcode and command line tools with Python 3.12+ for bundling. Build a minimal local preview using `./scripts/build-blood-preview.sh 0.3.0-alpha.4`; it copies the Blood core and notices but not third-party engines.
- For a complete **private local** preview, fetch the pinned Sequoia bottle inputs, build the additional HAP/HDR helper and get the signed LibreOffice/calibre DMGs from the exact declared URLs. Use the actual path to your Python executable and fresh work/output directories, e.g.:

```sh
python3.13 scripts/fetch-sequoia-bottles.py --cellar "$TMPDIR/rondo-sequoia-cellar"
RONDO_MEDIA_PYTHON=python3.13 scripts/build-media-helper.sh "$TMPDIR/ffmpeg-media"
RONDO_PYTHON=python3.13 RONDO_TARGET_MACOS=15.0 RONDO_BUNDLE_ENGINES=1 \
  RONDO_MEDIA_HELPER="$TMPDIR/ffmpeg-media" \
  ./scripts/build-blood-preview.sh 0.3.0-alpha.4 \
  --cellar "$TMPDIR/rondo-sequoia-cellar" --max-macos 15.0 \
  --libreoffice-dmg /path/to/LibreOffice.dmg --calibre-dmg /path/to/calibre.dmg
```

Run the package's smoke/test scripts with the resulting application path, including `test-blood-preview.sh`, `test-bundled-engines.sh`, `test-media-extras.sh`, and `test-durable-queue.sh`. See [bundled engines](BUNDLED-ENGINES.md), [media extras](MEDIA-EXTRAS.md) and [queue tests](durable-queue.md) for precise inputs/limits. Do not publish the resulting local DMG.

### Windows x64

- Use the Blood v0.0.30 compiler, matching Windows SDK/MSVC/LLVM tools per upstream build instructions and 7-Zip as a build-only extraction prerequisite. On a clean isolated Windows folder, with PowerShell:

```powershell
.\Windows\build.ps1 -BloodExe 'C:\path\to\blood.exe' -WithOffice
```

The script downloads SHA-256-pinned FFmpeg, Pandoc, 7-Zip, Poppler and qpdf. Optional `-WithOffice` fetches the signed LibreOffice MSI and creates an administrative image (not an ordinary installation). `-SkipBundle` reuses a prepared local tool directory for the existing integration suite; it is **not** a standalone engine-free build switch because media tests need external engines. `-RuntimeDll` can copy a locally provided signed redistributable DLL for private testing, subject to Microsoft's license. Copying a signed DLL does not establish a right to redistribute it publicly. Use the official [Visual C++ runtime prerequisite](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist) when appropriate. See [Windows README](../Windows/README.md).

Run `Rondo.Tests.exe`, `Rondo.ParityTests.exe`, `Windows/test-durable-queue.ps1` and `Rondo.exe --smoke-test` with the actual staged Windows build. Test Explorer interaction separately. Retain all notices in local folders. Do not upload the engine bundle, Office engine pack or whole ZIP as a public asset.

## Binary release: unresolved gates

These are the inspected **private local** payloads (macOS alpha.3 and Windows 0.1.4). Only the Rondo source is cleared for the source-release process above. Before reconsidering public binaries, inventory every shipped file (including statically linked components, fonts, libraries and vendor application plug-ins), preserve copyright and applicable license notices, confirm redistribution terms for each exact version, and make corresponding source and any required build/relinking materials available in the way the applicable licenses require. A hash, original signature, upstream homepage, Homebrew recipe or a link to a newer version is not a substitute for matching source. Review codec patent/licensing risks separately and check versions against current security advisories. Record the evidence in a release-specific manifest, and do not claim readiness until each unresolved item is reviewed.

| Engine/component in current local bundle | Evidence and remaining work before public binary distribution |
|---|---|
| Rondo and Windows radial geometry | Rondo MIT. Sweetch-derived rounded-sector layout retains both copyright holders and MIT text. Include both licenses and reference attribution in any package. The current Mac build script includes Blood notices but not a copy of Rondo LICENSE inside the app; fix before building a public app. |
| Blood 0.0.30 and first-party csv/yaml | MIT; top-level [LICENSE](https://github.com/anomalyco/blood/blob/c28f09053cb2fdabfd3bd6ee6aa8222ad3614309/LICENSE), [THIRD-PARTY-NOTICES.md](https://github.com/anomalyco/blood/blob/c28f09053cb2fdabfd3bd6ee6aa8222ad3614309/THIRD-PARTY-NOTICES.md), [UNICODE-LICENSE.txt](https://github.com/anomalyco/blood/blob/c28f09053cb2fdabfd3bd6ee6aa8222ad3614309/UNICODE-LICENSE.txt) and package.lock should accompany compiled helper on **both** platforms. These three files were compared against the pinned upstream commit. Windows local folder currently has only Rondo/Sweetch/engine notices at root, not the full Blood notices. |
| macOS FFmpeg 8.0.1_4 | Actual `ffmpeg -L` reports GPLv3-or-later. Pinned official Homebrew Sequoia bottle sources/recipes are identified in the provenance manifest and fetch script, including the corrected libvpx formula. Obtain exact FFmpeg source, Homebrew recipe revision, patches/build logs and matching source for all linked or incorporated dependencies, especially x264/x265 and other codecs. Include all license texts. [FFmpeg legal](https://ffmpeg.org/legal.html). |
| macOS optional ffmpeg-media 8.0.1 | Actual `-L` reports GPLv2-or-later; x264 r3222, Snappy 1.2.2 and zimg 3.0.6 statically built from pinned Sequoia archives. [Exact FFmpeg source](https://ffmpeg.org/releases/ffmpeg-8.0.1.tar.xz), verified source SHA, configure recipe and bottle provenance exist but matching dependency sources, patches, scripts and license/notice inventory still need assembling. |
| Windows Gyan FFmpeg 9.1 full | Actual `-L` reports GPLv3-or-later, `-buildconf` shows `--enable-gpl`, `--enable-version3`, `--enable-static`, and dozens of libraries; the current full static package alone is not adequate corresponding source. [Exact vendor release](https://github.com/GyanD/codexffmpeg/releases/tag/9.1), record exact configure flags and collect matching versions, source/patches and build/relink instructions for every incorporated library or make a smaller source-verifiable build. |
| Pandoc (Mac 3.9, Win 3.15) | GPL-2.0-or-later. [Mac source release](https://github.com/jgm/pandoc/releases/tag/3.9), [Win source release](https://github.com/jgm/pandoc/releases/tag/3.15). Include exact compiled Haskell package/source set and all incorporated copyright notices (not just COPYING/COPYRIGHT). |
| 7-Zip (Mac 26.00, Win extra 26.07) | LGPL/BSD and potentially unRAR restrictions. [Source/releases](https://github.com/ip7z/7zip/releases), [official license context](https://www.7-zip.org/). Identify actual variant, matching source and changes, notice restrictions and relinking rights; don't mix differing 7zz/7za sources. |
| Mac cwebp 1.6.0 | [libwebp v1.6.0](https://github.com/webmproject/libwebp/tree/v1.6.0), BSD-style license/patent grant. Preserve notices/patent grant and matching sources/recipes of linked components. |
| LibreOffice 26.8.4 (Mac/Win) | MPL-2.0 and other/third-party licenses. [Exact source family](https://download.documentfoundation.org/libreoffice/src/26.8.4/). Retain vendor notices, check source availability for vendor binaries, extensions, fonts and other packaged libraries. MSI signature was verified prior to Windows administrative extraction, which does not by itself settle redistribution. |
| calibre 9.21.0 (Mac only) | GPLv3; [exact release source](https://download.calibre-ebook.com/9.21.0/), [license explanation](https://manual.calibre-ebook.com/en/faq.html). Inspect bundled Python, Qt, plug-ins/dependencies and notices/source; intact vendor signature does not transfer compliance responsibility. |
| Poppler 26.09.0-0 (Windows) | GPL and other dependencies. [Exact vendor binary release](https://github.com/oschwartz10612/poppler-windows/releases/tag/v26.09.0-0); collect exact Poppler source/build recipe and dependency sources, licensing notices and redistribution terms for all included DLLs/data. |
| qpdf 12.4.4 (Windows) | Apache-2.0 and transitive components. [Exact source/release](https://github.com/qpdf/qpdf/releases/tag/v12.4.4); ensure Apache license/required notices and applicable transitive material, not just generated HTML docs. |
| vcruntime140.dll (Windows) | Microsoft signed build 14.52.37029.0, required by compiled Blood core. [Redistribution is conditional](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files) on applicable Visual Studio terms; verify the specific redist file and license from the licensed installation. Alternative: do not distribute the DLL; require the official Microsoft runtime installed independently. |

Mac provenance inventory additionally contains OpenSSL 3.6.1, libvpx 1.16.0, dav1d 1.5.3, LAME 3.100, Opus 1.6.1, SVT-AV1 4.0.1, x264 r3222, x265 4.1, GMP 6.3.0, libpng 1.6.55, jpeg-turbo 3.1.3, libtiff 4.7.1_1, zstd 1.5.7_1 and xz 5.8.2. Use the pinned formula provenance already generated by the bundler to identify the exact upstream archive/patches, not current HEAD. Check LGPL obligations for relevant libraries, BSD/MIT/Apache notice and patent terms, and build/link details. The supplemental helper separately adds Snappy/zimg. The Windows full FFmpeg build has a substantially larger dependency set than this Mac CLI closure; do not infer identical notices.

## A possible thin binary release later

A Rondo/Blood-only build is a narrower distribution problem (the inspected Mac helper links only system libSystem; the Windows helper needs system DLLs/UCRT and vcruntime). It would intentionally lose external-engine features. It has **not** been prepared or released as part of this source-only prerelease. To qualify it later:

1. Build on a neutral clean host with exact reviewed source, no bundled engines, no Office/PDF/media executables, no proprietary binaries or private data. For Windows omit the local MSVC DLL and link the official prerequisite unless redistribution rights are independently verified; compile/test a truly engine-free configuration, not the existing full parity suite only.
2. Package all Rondo/Sweetch/Blood notices and pinned dependency lock/provenance, and verify every included file and import/link dependency. Record SHA-256 and exact source commit. Verify permissions, signatures and platform support. Test actual thin executable with external engine paths absent; it must hide unsupported operations or report them explicitly.
3. Scan staged binaries and metadata for accidental host paths and credentials; the inspected local Mac application executable and media-helper `config.log` contained local build-path strings. Keep such private build logs off public releases. Do not alter cryptographically signed vendor payloads to conceal a local build path; create a clean, correctly signed build instead.
4. Review the actual staged archive against the intended manifests, then publish only an explicitly approved and tested variant marked thin. Do not present it as the full portable bundle.
