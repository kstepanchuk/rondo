# Rondo · Windows alpha (x64)

A portable experimental Windows front end for the same Rondo BloodCore used on macOS. It does not use or require the SwiftUI/AppKit macOS front end.

## Run

Extract the entire archive and open `Rondo.exe`. The `rondo-blood-core.exe` file must stay alongside it.
Windows 10/11 x64 with .NET Framework 4.5+ (normally preinstalled), UCRT; the release includes the app-local Microsoft VC runtime. This experimental build is unsigned.
Drop supported local UTF-8 files into the window, choose a conversion and optional output folder, then click Convert (Конвертировать). The default output is beside the input. Existing paths are never overwritten; a numeric suffix is added.

Supported: SRT ↔ VTT; CSV ↔ JSON; YAML ↔ JSON; CSV ↔ YAML. YAML supports the subset implemented in BloodCore; unsupported input fails instead of producing invented data.
Maximum input 32 MB; mixed source formats need separate runs with the matching conversion. No sending files online. No opening or executing input files.
Media, images, Office/PDF engines and macOS menu bar/Quick Actions are not provided in this Windows alpha.

## Build from source

Use the official Blood 0.0.30 Windows x64 release, Clang/LLD 16+ and MSVC C++/Windows SDK. Blood and native linker instructions: https://github.com/anomalyco/blood/blob/v0.0.30/docs/windows-bootstrap.md
After putting `blood.exe`, `clang.exe`, and `lld-link.exe` on your current PATH, run the following from the repository root:

```powershell
.\Windows\build.ps1
```

This runs the existing Blood unit tests, compiles the core, builds the WinForms front end with the Windows .NET Framework compiler, verifies all eight conversions through the same GUI conversion routine with Cyrillic paths and UTF-8, tests error handling and no overwrites, then performs a WinForms handle startup test. Bundle `Rondo.exe`, `rondo-blood-core.exe`, and the redistributable x64 `vcruntime140.dll` from the official MSVC Redist directory, this README and applicable license notices. Do not bundle the development tools.

CLI also available:
```powershell
.\rondo-blood-core.exe --version
.\rondo-blood-core.exe csv-to-json 'C:\path\data.csv'
```
The CLI writes UTF-8 to standard output; GUI writes those original output bytes to disk.

