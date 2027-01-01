[CmdletBinding()]
param(
    [string]$BloodExe='blood.exe',
    [string]$OutputDir=(Join-Path $PSScriptRoot '..\dist-blood-windows'),
    [switch]$SkipBundle,
    [switch]$Thin,
    [switch]$WithOffice,
    [string]$BloodNoticesDir,
    [string]$RuntimeDll
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$OutputDir=[IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force $OutputDir|Out-Null
$BloodExe=(Get-Command $BloodExe -CommandType Application -ErrorAction Stop).Source
if($Thin){
    if($WithOffice -or $RuntimeDll){throw 'Thin preview must not include Office or the local MSVC runtime DLL.'}
    if((Test-Path -LiteralPath (Join-Path $OutputDir 'tools')) -or (Test-Path -LiteralPath (Join-Path $OutputDir 'vcruntime140.dll'))){throw 'Use a fresh engine-free output directory for a thin preview.'}
}elseif(!$SkipBundle){
    & "$PSScriptRoot\bundle-tools.ps1" -OutputDir $OutputDir -WithOffice:$WithOffice
}
& "$PSScriptRoot\build-blood-core.ps1" -BloodExe $BloodExe -Output (Join-Path $OutputDir 'rondo-blood-core.exe')
if($RuntimeDll){
    if((Get-AuthenticodeSignature -LiteralPath $RuntimeDll).Status -ne 'Valid'){throw 'Invalid runtime DLL signature'}
    Copy-Item -LiteralPath $RuntimeDll -Destination (Join-Path $OutputDir 'vcruntime140.dll')
}
$csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$files=@('Rondo.cs','Radial.cs','Engines.cs','Tables.cs','BatchTools.cs','DurableQueue.cs','QueueManager.cs')|ForEach-Object{Join-Path $PSScriptRoot $_}
$common=@('/nologo','/platform:x64','/codepage:65001','/reference:System.Windows.Forms.dll','/reference:System.Drawing.dll','/reference:Microsoft.CSharp.dll','/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll','/reference:System.Xml.Linq.dll','/reference:System.Runtime.Serialization.dll',"/win32manifest:$PSScriptRoot\Rondo.exe.manifest")
$app=Join-Path $OutputDir 'Rondo.exe'
& $csc @common /target:winexe "/win32icon:$PSScriptRoot\Rondo.ico" "/out:$app" @files
if($LASTEXITCODE -ne 0){throw 'GUI build failed'}
Copy-Item -LiteralPath "$PSScriptRoot\Rondo.exe.config" -Destination ($app+".config") -Force
$test=Join-Path $OutputDir 'Rondo.Tests.exe'
& $csc @common /target:exe /main:Rondo.Windows.Tests "/out:$test" @files "$PSScriptRoot\Tests.cs"
if($LASTEXITCODE -ne 0){throw 'Unit integration compile failed'}
Copy-Item -LiteralPath "$PSScriptRoot\Rondo.exe.config" -Destination ($test+".config") -Force
& $test
if($LASTEXITCODE -ne 0){throw 'Unit integration tests failed'}
if(!$Thin){
    $test=Join-Path $OutputDir 'Rondo.ParityTests.exe'
    & $csc @common /target:exe /main:Rondo.Windows.ParityTests "/out:$test" @files "$PSScriptRoot\ParityTests.cs"
    if($LASTEXITCODE -ne 0){throw 'Parity test compile failed'}
    Copy-Item -LiteralPath "$PSScriptRoot\Rondo.exe.config" -Destination ($test+".config") -Force
    & $test
    if($LASTEXITCODE -ne 0){throw 'Parity tests failed'}
}else{Write-Host "Thin preview: external-engine parity tests intentionally not run."}
$queueTest=Join-Path $OutputDir 'Rondo.QueueTests.exe'
& $csc @common /target:exe /main:Rondo.Windows.DurableQueueTests "/out:$queueTest" "$PSScriptRoot\DurableQueue.cs" "$PSScriptRoot\DurableQueueTests.cs"
if($LASTEXITCODE -ne 0){throw 'Queue tests compile failed'}
Copy-Item -LiteralPath "$PSScriptRoot\Rondo.exe.config" -Destination ($queueTest+".config") -Force
& "$PSScriptRoot\test-durable-queue.ps1" -OutputDir $OutputDir
$p=Start-Process -FilePath $app -ArgumentList '--smoke-test' -Wait -PassThru -WindowStyle Hidden
if($p.ExitCode -ne 0){throw 'WinForms startup smoke test failed'}
& "$PSScriptRoot\pack-notices.ps1" -OutputDir $OutputDir -BloodExe $BloodExe -BloodNoticesDir $BloodNoticesDir
& "$PSScriptRoot\test-long-path-config.ps1" -OutputDir $OutputDir
Write-Host "Blood tests, Windows integration, queue, WinForms startup smoke and root notices passed (thin=$Thin)."
