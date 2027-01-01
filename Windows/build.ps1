[CmdletBinding()]
param(
    [string]$BloodExe='blood.exe',
    [string]$OutputDir=(Join-Path $PSScriptRoot '..\dist-blood-windows'),
    [switch]$SkipBundle,
    [switch]$WithOffice,
    [string]$BloodNoticesDir,
    [string]$RuntimeDll
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$OutputDir=[IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force $OutputDir|Out-Null
if(Test-Path $BloodExe){$BloodExe=(Resolve-Path $BloodExe).Path}
if(!$SkipBundle){& "$PSScriptRoot\bundle-tools.ps1" -OutputDir $OutputDir -WithOffice:$WithOffice}
$env:BLOOD_CPU='x86-64'
Push-Location (Join-Path $root 'BloodCore')
try{
    & $BloodExe --version;if($LASTEXITCODE -ne 0){throw 'Blood unavailable'}
    & $BloodExe test;if($LASTEXITCODE -ne 0){throw 'Blood unit tests failed'}
    & $BloodExe build rondocore.main -o (Join-Path $OutputDir 'rondo-blood-core.exe')
    if($LASTEXITCODE -ne 0){throw 'Blood build failed'}
}finally{Pop-Location}
if($RuntimeDll){
    if((Get-AuthenticodeSignature -LiteralPath $RuntimeDll).Status -ne 'Valid'){throw 'Invalid runtime DLL signature'}
    Copy-Item -LiteralPath $RuntimeDll -Destination (Join-Path $OutputDir 'vcruntime140.dll')
}
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$files=@('Rondo.cs','Radial.cs','Engines.cs','Tables.cs','BatchTools.cs','DurableQueue.cs','QueueManager.cs')|ForEach-Object{Join-Path $PSScriptRoot $_}
$common=@('/nologo','/platform:x64','/codepage:65001','/reference:System.Windows.Forms.dll','/reference:System.Drawing.dll','/reference:Microsoft.CSharp.dll','/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll','/reference:System.Xml.Linq.dll','/reference:System.Runtime.Serialization.dll')
$app=Join-Path $OutputDir 'Rondo.exe'
& $csc @common /target:winexe "/win32icon:$PSScriptRoot\Rondo.ico" "/out:$app" @files
if($LASTEXITCODE -ne 0){throw 'GUI build failed'}
$test=Join-Path $OutputDir 'Rondo.Tests.exe'
& $csc @common /target:exe /main:Rondo.Windows.Tests "/out:$test" @files "$PSScriptRoot\Tests.cs"
if($LASTEXITCODE -ne 0){throw 'Unit integration compile failed'}
& $test
if($LASTEXITCODE -ne 0){throw 'Unit integration tests failed'}
$test=Join-Path $OutputDir 'Rondo.ParityTests.exe'
& $csc @common /target:exe /main:Rondo.Windows.ParityTests "/out:$test" @files "$PSScriptRoot\ParityTests.cs"
if($LASTEXITCODE -ne 0){throw 'Parity test compile failed'}
& $test
if($LASTEXITCODE -ne 0){throw 'Parity tests failed'}
$queueTest=Join-Path $OutputDir 'Rondo.QueueTests.exe'
& $csc @common /target:exe /main:Rondo.Windows.DurableQueueTests "/out:$queueTest" "$PSScriptRoot\DurableQueue.cs" "$PSScriptRoot\DurableQueueTests.cs"
if($LASTEXITCODE -ne 0){throw 'Queue tests compile failed'}
& "$PSScriptRoot\test-durable-queue.ps1" -OutputDir $OutputDir
$p=Start-Process -FilePath $app -ArgumentList '--smoke-test' -Wait -PassThru -WindowStyle Hidden
if($p.ExitCode -ne 0){throw 'WinForms startup smoke test failed'}
& "$PSScriptRoot\pack-notices.ps1" -OutputDir $OutputDir -BloodExe $BloodExe -BloodNoticesDir $BloodNoticesDir
Write-Host 'Blood tests, Windows integration and parity tests, WinForms startup smoke test and root notices verified.'
