[CmdletBinding()]
param(
    [string]$BloodExe = 'blood.exe',
    [string]$OutputDir = (Join-Path $PSScriptRoot '..\dist-blood-windows')
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$OutputDir = [IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force $OutputDir | Out-Null
if (Test-Path $BloodExe) { $BloodExe = (Resolve-Path $BloodExe).Path }
$env:BLOOD_CPU = 'x86-64'
Push-Location (Join-Path $root 'BloodCore')
try {
    & $BloodExe --version
    if ($LASTEXITCODE -ne 0) { throw 'Blood unavailable' }
    & $BloodExe test
    if ($LASTEXITCODE -ne 0) { throw 'Blood unit tests failed' }
    & $BloodExe build rondocore.main -o (Join-Path $OutputDir 'rondo-blood-core.exe')
    if ($LASTEXITCODE -ne 0) { throw 'Blood build failed' }
} finally { Pop-Location }

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$main = Join-Path $PSScriptRoot 'Rondo.cs'
$radial = Join-Path $PSScriptRoot 'Radial.cs'
$tests = Join-Path $PSScriptRoot 'Tests.cs'
$app = Join-Path $OutputDir 'Rondo.exe'
$testExe = Join-Path $OutputDir 'Rondo.Tests.exe'
& $csc /nologo /target:winexe /platform:x64 /codepage:65001 /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:Microsoft.CSharp.dll /out:$app $main $radial
if ($LASTEXITCODE -ne 0) { throw 'GUI build failed' }
& $csc /nologo /target:exe /platform:x64 /codepage:65001 /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:Microsoft.CSharp.dll /main:Rondo.Windows.Tests /out:$testExe $main $radial $tests
if ($LASTEXITCODE -ne 0) { throw 'Integration test build failed' }
& $testExe
if ($LASTEXITCODE -ne 0) { throw 'Integration tests failed' }
$p = Start-Process -FilePath $app -ArgumentList '--smoke-test' -Wait -PassThru -WindowStyle Hidden
if ($p.ExitCode -ne 0) { throw 'WinForms startup smoke test failed' }
Write-Host 'Blood tests, all 8 integration conversions and WinForms startup smoke test passed.'
