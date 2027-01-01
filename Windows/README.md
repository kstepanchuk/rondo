# Rondo · Windows gesture preview (x64)

Windows build of Rondo with the original circular menu and shared BloodCore. The workflow and rounded wheel geometry are informed by [Sweetch](https://github.com/krllmrzv/Sweetch); see LICENSE-Sweetch.txt and THIRD-PARTY-NOTICES-Rondo-Windows.md for attribution.

## Start

Exit an older Rondo build via its tray menu (if running). Extract the entire archive and launch `Rondo.exe`. The app appears in the Windows notification area. Keep `rondo-blood-core.exe` and `vcruntime140.dll` next to it. Windows 10/11 x64 with .NET Framework 4.5+ (normally preinstalled), UCRT. This experimental build is unsigned.

1. Start dragging a file. **Tap and release Shift while still dragging**. The round wheel appears at the pointer; no need to keep holding Shift.
2. Tap Ctrl for tools or Alt for actions, or tap Shift for conversions. Tapping the same modifier again toggles repeat of a matching last operation. Drop on a sector. Esc cancels.
3. For selected Explorer files use Ctrl+Alt+Space (if occupied, the app tries Ctrl+Alt+R; the actual shortcut appears in settings). Tab switches rings; arrows and Enter select. You can also use the ring tabs or click any sector.

Double-click the Rondo tray icon for settings: dark/light/system appearance, pause gestures, choose files, or open the ordinary fallback window. The tray also offers a wheel for explicitly selected clipboard files. The gesture handler reads drag position and modifier taps; it does not record ordinary keystrokes or transmit file data.

The conversion wheel supports SRT ↔ VTT; CSV ↔ JSON; YAML ↔ JSON; CSV ↔ YAML. YAML supports the subset implemented in BloodCore; unsupported input fails instead of producing invented data. Input limit 32 MB. Original files are preserved, and results use unique names in their folders. Mixed types without common conversion are not offered incompatible formats.

Tools: SHA-256, strict UTF-8 check (32 MB maximum), file size/details. Actions: copy local path, open containing folder. Only these implemented operations are shown. Media, images, Office/PDF engines, virtual files, web links, raw clipboard images and advanced Sweetch tools are not included. Other file-source apps, elevated drag and mixed DPI are unverified.

## Build from source

Use the official Blood 0.0.30 Windows x64 release, Clang/LLD 16+ and MSVC C++/Windows SDK. See https://github.com/anomalyco/blood/blob/v0.0.30/docs/windows-bootstrap.md.

```powershell
.\Windows\build.ps1
```

This runs existing Blood unit tests, compiles the core, builds the WinForms front end with the Windows .NET Framework compiler, verifies all eight conversions through the GUI conversion routine with Cyrillic paths and UTF-8, tests error handling, output collisions, wheel geometry, compatible rings and tool algorithms, then performs a WinForms handle startup test. Bundle only Rondo.exe, rondo-blood-core.exe, official MSVC app-local x64 vcruntime140.dll, this README and applicable license notices.

Live QA on a Windows 11 desktop: actual Explorer CSV drag + Shift tap (released before the wheel appears) produced JSON; Ctrl and Alt taps in the same drag switched both rings; Escape cancelled. Captured the actual interactive window and inspected its three layouts. The final shortcut fallback was added when an earlier Rondo version held the default shortcut; further physical GUI tests were stopped when foreground changed. Unit, integration and startup tests cover the final package. The earlier preview's Explorer selection hotkey was tested, but the new fallback shortcut has not been reverified. Windows 10 and other environments are not verified.

CLI:
```powershell
.\rondo-blood-core.exe --version
.\rondo-blood-core.exe csv-to-json 'C:\path\data.csv'
```
