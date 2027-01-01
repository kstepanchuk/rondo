# Rondo · Windows radial alpha (x64)

An experimental portable Windows build of Rondo with the original application's defining circular drag-and-drop menu and the same BloodCore as macOS.

## Use

Extract the entire archive and launch `Rondo.exe`. The app lives in the Windows notification area. Keep `rondo-blood-core.exe` and `vcruntime140.dll` beside it. Windows 10/11 x64 with .NET Framework 4.5+ (normally preinstalled), UCRT. This experimental build is unsigned.

- In Explorer, start dragging a supported file, hold **Shift** and move the pointer. The wheel appears centered at the pointer; hover a format sector and release the file on it. It copies/converts, never moves the source. The card shows the proposed filename.
- Select files in Explorer, then use **Ctrl+Alt+Space** to open the wheel; click or use arrow keys and Enter. Esc (or clicking the center/outside) cancels.
- Double-click the Rondo tray icon to choose files and open the wheel. The tray menu also has an ordinary file picker/window as fallback, instructions and Exit. If the hotkey is in use, use the tray.
- The wheel is topmost and non-activating during external drag; the actual OLE CF_HDROP data determines the supported operations. The active source files are never executed. Same-folder results receive numeric suffixes if needed.

Supported: SRT ↔ VTT; CSV ↔ JSON; YAML ↔ JSON; CSV ↔ YAML. YAML supports the subset implemented in BloodCore; unsupported input fails instead of producing invented data.
Maximum input 32 MB; mixed source formats without a common supported conversion must be processed separately. No uploads. Explorer-only global drag gesture; other applications and virtual desktops/elevated Explorer are not verified. Windows shell integration may differ by Explorer version. Media, images, Office/PDF engines and macOS-only gestures/pages are not provided in this alpha.

## Build from source

Use the official Blood 0.0.30 Windows x64 release, Clang/LLD 16+ and MSVC C++/Windows SDK. Blood and native linker instructions: https://github.com/anomalyco/blood/blob/v0.0.30/docs/windows-bootstrap.md
After putting `blood.exe`, `clang.exe`, and `lld-link.exe` on your current PATH, run from the repository root:

```powershell
.\Windows\build.ps1
```

This runs existing Blood unit tests, compiles the core, builds the WinForms front end with the Windows .NET Framework compiler, verifies all eight conversions through the GUI conversion routine with Cyrillic paths and UTF-8, tests error handling, no overwrites, geometry and compatible format filtering, then performs a WinForms handle startup test. Bundle only `Rondo.exe`, `rondo-blood-core.exe`, and the redistributable x64 `vcruntime140.dll` from the official MSVC Redist directory, this README and applicable license notices.

Live QA on a Windows desktop: actual Explorer CSV drag + held Shift, wheel hover and release to JSON succeeded; repeating saved a unique filename and preserved the original. Esc during drag hid the wheel and produced no file. Selected CSV + Ctrl+Alt+Space opened the wheel, click on YAML sector succeeded. Live window capture verified circular layout, hover and filename card. Windows 10, mixed DPI/multiple screens, file promises, cross-app drags and elevated apps were not tested.

CLI also available:
```powershell
.\rondo-blood-core.exe --version
.\rondo-blood-core.exe csv-to-json 'C:\path\data.csv'
```
The CLI writes UTF-8 to standard output; GUI writes those original output bytes to disk.
