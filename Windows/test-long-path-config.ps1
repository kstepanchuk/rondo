[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputDir)
$ErrorActionPreference='Stop'
$OutputDir=[IO.Path]::GetFullPath($OutputDir)
$fixtures=Join-Path $env:TEMP ('rondo-longpath-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixtures|Out-Null
Write-Host "Long-path fixtures: $fixtures"
$kits=Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Windows Kits\10\bin'
$mt=Get-ChildItem -LiteralPath $kits -Directory | Sort-Object Name -Descending | ForEach-Object {Join-Path $_.FullName 'x64\mt.exe'} | Where-Object {Test-Path -LiteralPath $_ -PathType Leaf} | Select-Object -First 1
if(!$mt){throw 'Windows SDK manifest tool mt.exe not found'}
$executables=@('Rondo.exe','Rondo.Tests.exe','Rondo.QueueTests.exe','Rondo.ParityTests.exe')
foreach($name in $executables){
    $exe=Join-Path $OutputDir $name
    if(!(Test-Path -LiteralPath $exe -PathType Leaf)){
        if($name -eq 'Rondo.exe'){throw 'Rondo.exe missing'}
        continue
    }
    $cfg=$exe+'.config'
    if(!(Test-Path -LiteralPath $cfg)){throw "Missing $name.config"}
    [xml]$config=Get-Content -LiteralPath $cfg -Raw
    $overrides=[string]$config.configuration.runtime.AppContextSwitchOverrides.value
    if($config.configuration.startup.supportedRuntime.sku -ne '.NETFramework,Version=v4.6.2' -or
       $overrides -notmatch '(^|;)Switch\.System\.IO\.UseLegacyPathHandling=false(;|$)' -or
       $overrides -notmatch '(^|;)Switch\.System\.IO\.BlockLongPaths=false(;|$)'){throw "Incorrect long-path runtime config: $name"}
    $manifestPath=Join-Path $fixtures ($name+'.manifest')
    & $mt '-nologo' "-inputresource:$exe;#1" "-out:$manifestPath"
    if($LASTEXITCODE -ne 0){throw "Cannot inspect embedded manifest on $name"}
    [xml]$manifest=Get-Content -LiteralPath $manifestPath -Raw
    $node=$manifest.SelectSingleNode("//*[local-name()='longPathAware' and namespace-uri()='http://schemas.microsoft.com/SMI/2016/WindowsSettings']")
    if(!$node -or $node.InnerText -ne 'true'){throw "Embedded longPathAware missing for $name"}
    Write-Host "PASS ${name}: embedded manifest and .NET 4.6.2+ long-path switches"
}
# The per-process switches don't override OS policy. No registry setting is changed.
$enabled=(Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled -ErrorAction SilentlyContinue).LongPathsEnabled
$build=[Environment]::OSVersion.Version.Build
if($enabled -ne 1 -or $build -lt 14393){
    Write-Host 'SKIP actual >260-character operation: OS long-path policy unavailable. Embedded opt-in verified.'
    return
}
# PowerShell 7 or .NET 4.6.2+ must be able to create the fixture; the Rondo process
# then exercises its own .NET configuration, actual durable native CSV->XLSX path.
$deep=$fixtures
foreach($part in 1..4){$deep=Join-Path $deep ('component-'+('x'*55)+$part)}
New-Item -ItemType Directory -Force $deep|Out-Null
$source=Join-Path $deep 'long-input.csv'
$target=Join-Path $deep 'long-input.xlsx'
if($source.Length -le 260){throw 'Long path fixture too short'}
$fixtureText='name,city'+[Environment]::NewLine+'Anna,Kurgan'+[Environment]::NewLine
[IO.File]::WriteAllText($source,$fixtureText,(New-Object Text.UTF8Encoding($false)))
$journal=Join-Path $fixtures 'journal'
$cmd='--queue-app-test "'+$journal+'" csv-xlsx "'+$source+'"'
$proc=Start-Process -FilePath (Join-Path $OutputDir 'Rondo.exe') -ArgumentList $cmd -WindowStyle Hidden -Wait -PassThru
if($proc.ExitCode -ne 0 -or !(Test-Path -LiteralPath $target -PathType Leaf)){throw "Actual native conversion on >260-character input failed ($($proc.ExitCode))"}
if([IO.File]::ReadAllText($source) -ne $fixtureText){throw 'Source changed'}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip=[IO.Compression.ZipFile]::OpenRead($target)
try{if(!$zip.GetEntry('xl/worksheets/sheet1.xml')){throw 'Wrong XLSX content'}}finally{$zip.Dispose()}
Write-Host "PASS actual Rondo queue/native XLSX output with $($source.Length)-character input path; original preserved."