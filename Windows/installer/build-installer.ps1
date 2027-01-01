[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$CoreExe,
    [Parameter(Mandatory=$true)][string]$BloodExe,
    [Parameter(Mandatory=$true)][string]$ISCC,
    [Parameter(Mandatory=$true)][string]$OutputDir,
    [string]$BloodNoticesDir
)
$ErrorActionPreference='Stop'
$win=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$CoreExe=(Resolve-Path -LiteralPath $CoreExe).Path
$BloodExe=(Get-Command $BloodExe -CommandType Application -ErrorAction Stop).Source
$bloodVersion=((& $BloodExe --version) -join [Environment]::NewLine).Trim()
if($LASTEXITCODE -ne 0 -or $bloodVersion -notmatch '^blood 0\.0\.30(?:\s|$)'){throw 'Installer requires Blood 0.0.30'}
$coreVersion=((& $CoreExe --version) -join [Environment]::NewLine).Trim()
if($LASTEXITCODE -ne 0 -or $coreVersion -notmatch '^rondo-blood-core .+\(Blood 0\.0\.30\)$'){throw 'Installer helper version mismatch'}
$ISCC=(Resolve-Path -LiteralPath $ISCC).Path
$OutputDir=[IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force $OutputDir|Out-Null
if(Test-Path (Join-Path $OutputDir 'Rondo-Blood-0.1.6-preview-win-x64-Setup.exe')){throw 'Use a new installer output folder.'}
$payload=Join-Path $OutputDir ('payload-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $payload|Out-Null
# Core input must be a verified Blood binary built from current BloodCore source.
# Native runtime is deliberately not copied from the full private bundle.
Copy-Item -LiteralPath $CoreExe -Destination (Join-Path $payload 'rondo-blood-core.exe')
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$files=@('Rondo.cs','Radial.cs','Engines.cs','Tables.cs','BatchTools.cs','DurableQueue.cs','QueueManager.cs')|ForEach-Object{Join-Path $win $_}
$common=@('/nologo','/platform:x64','/codepage:65001','/reference:System.Windows.Forms.dll','/reference:System.Drawing.dll','/reference:Microsoft.CSharp.dll','/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll','/reference:System.Xml.Linq.dll','/reference:System.Runtime.Serialization.dll',"/win32manifest:$win\Rondo.exe.manifest")
& $csc @common /target:winexe "/win32icon:$win\Rondo.ico" "/out:$payload\Rondo.exe" @files
if($LASTEXITCODE -ne 0){throw 'GUI build failed'}
Copy-Item -LiteralPath "$win\Rondo.exe.config" -Destination $payload
& "$win\pack-notices.ps1" -OutputDir $payload -BloodExe $BloodExe -BloodNoticesDir $BloodNoticesDir
Copy-Item -LiteralPath "$PSScriptRoot\Engine-Setup.html","$win\bundle-tools.ps1" -Destination $payload
Copy-Item -LiteralPath (Join-Path (Split-Path $ISCC -Parent) 'license.txt') -Destination (Join-Path $payload 'LICENSE-InnoSetup.txt')
'Rondo Blood Preview 0.1.6; owned installation marker'|Set-Content -LiteralPath "$payload\rondo-preview.install" -Encoding ASCII
@("Rondo Blood Preview 0.1.6 Windows x64", "Managed GUI SHA256: $((Get-FileHash "$payload\Rondo.exe").Hash)", "Blood core SHA256: $((Get-FileHash "$payload\rondo-blood-core.exe").Hash)", "Only Rondo and Blood binaries. Microsoft and third-party engines are separate.", "No automatic downloads, installation for current user.") | Set-Content -LiteralPath "$payload\BUILD-MANIFEST.txt" -Encoding UTF8
$allowed=@('Rondo.exe','Rondo.exe.config','rondo-blood-core.exe','LICENSE','LICENSE-Sweetch.txt','LICENSE-InnoSetup.txt','LICENSE-Blood.txt','THIRD-PARTY-NOTICES.md','THIRD-PARTY-NOTICES-Blood.md','UNICODE-LICENSE.txt','package.lock','README.md','Engine-Setup.html','bundle-tools.ps1','rondo-preview.install','BUILD-MANIFEST.txt')
$actual=Get-ChildItem -LiteralPath $payload -Force
if($actual.Count -ne $allowed.Count -or ($actual|Where-Object {$_.PSIsContainer -or $_.Name -notin $allowed})){throw 'Installer payload allowlist violation'}
& $ISCC "/DPayload=$payload" "/O$OutputDir" "$PSScriptRoot\Rondo.iss"
if($LASTEXITCODE -ne 0){throw 'Inno compiler failed'}
& "$win\test-long-path-config.ps1" -OutputDir $payload
Write-Host "Installer compiled with allowlisted thin payload: $payload"
Get-FileHash -LiteralPath (Join-Path $OutputDir 'Rondo-Blood-0.1.6-preview-win-x64-Setup.exe')
