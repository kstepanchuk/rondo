[CmdletBinding()]
param([string]$OutputDir)
$ErrorActionPreference='Stop'
$OutputDir=[IO.Path]::GetFullPath($OutputDir)
$exe=Join-Path $OutputDir 'Rondo.exe'
$unit=Join-Path $OutputDir 'Rondo.QueueTests.exe'
if(!(Test-Path -LiteralPath $exe) -or !(Test-Path -LiteralPath $unit)){throw 'Build queue test executables first'}
$root=Join-Path $env:TEMP ('rondo-windows-queue-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root|Out-Null
Write-Host "Fixtures: $root"
$utf8=New-Object System.Text.UTF8Encoding($false)
$nl=[Environment]::NewLine
function TextFile([string]$path,[string]$text){[IO.File]::WriteAllText($path,$text,$utf8)}
function ArgsQuoted([string[]]$items){return (($items|ForEach-Object {'"'+$_+'"'} ) -join ' ')}
function RunApp([string[]]$items,[int]$expected=0){
    $p=Start-Process -FilePath $exe -ArgumentList (ArgsQuoted $items) -WindowStyle Hidden -PassThru -Wait
    if($p.ExitCode -ne $expected){throw "Unexpected Rondo exit: $($p.ExitCode); expected $expected"}
}
function Journal([string]$path){return (Get-Content -LiteralPath (Join-Path $path 'journal-v1.json') -Raw|ConvertFrom-Json)}
& $unit (Join-Path $root 'unit')
if($LASTEXITCODE -ne 0){throw 'Queue failure-injection suite failed'}
foreach($mode in 'plan','move'){
    $crash=Join-Path $root ("crash-"+$mode)
    & $unit $crash $mode
    if($LASTEXITCODE -ne 42){throw 'Expected process termination exit 42'}
    & $unit $crash resume
    if($LASTEXITCODE -ne 0){throw 'Queue process recovery failed'}
}
$batch=Join-Path $root 'batch';New-Item -ItemType Directory $batch|Out-Null
TextFile "$batch\один.csv" ("name,city"+$nl+"Анна,Курган"+$nl)
TextFile "$batch\два.csv" ("name,city"+$nl+"Пётр,Москва"+$nl)
TextFile "$batch\один.json" "preserve"
RunApp @('--queue-app-test',"$batch\journal",'csv-to-json',"$batch\один.csv","$batch\два.csv")
if([IO.File]::ReadAllText("$batch\один.json") -ne 'preserve'){throw 'Existing collision overwritten'}
if(([IO.File]::ReadAllText("$batch\один (2).json")|ConvertFrom-Json).name -ne 'Анна'){throw 'Wrong Cyrillic first output'}
if(([IO.File]::ReadAllText("$batch\два.json")|ConvertFrom-Json).city -ne 'Москва'){throw 'Wrong second output'}
$j=Journal "$batch\journal"
if($j.Jobs.Count -ne 2 -or @($j.Jobs|Where-Object {$_.Phase -ne 4}).Count -ne 0){throw 'Batch journal not completed'}
Write-Host 'PASS actual application queue converted two Cyrillic CSVs without overwriting existing result'
$invalid=Join-Path $root 'invalid';New-Item -ItemType Directory $invalid|Out-Null
TextFile "$invalid\bad.csv" ('name,city'+$nl+'"unclosed,Kurgan'+$nl)
TextFile "$invalid\good.csv" ("name,city"+$nl+"Анна,Курган"+$nl)
RunApp @('--queue-app-test',"$invalid\journal",'csv-to-json',"$invalid\bad.csv","$invalid\good.csv") 1
$j=Journal "$invalid\journal"
if((Test-Path -LiteralPath "$invalid\bad.json") -or !(Test-Path -LiteralPath "$invalid\good.json") -or $j.Jobs[0].Phase -ne 6 -or $j.Jobs[0].Attempts -ne 1 -or $j.Jobs[1].Phase -ne 4){throw 'Bad input did not remain terminal with valid sibling'}
Write-Host 'PASS actual malformed Blood input fails exactly once while sibling succeeds'
$watch=Join-Path $root 'watch';$watchJournal=Join-Path $root 'watch-journal'
New-Item -ItemType Directory $watch|Out-Null
TextFile "$watch\old.csv" ("name,city"+$nl+"Old,City"+$nl)
$p=Start-Process -FilePath $exe -ArgumentList (ArgsQuoted @('--queue-watch-test',$watchJournal,$watch,'csv-to-json','10')) -WindowStyle Hidden -PassThru
try{
    $deadline=[DateTime]::UtcNow.AddSeconds(12)
    do{
        Start-Sleep -Milliseconds 200
        if($p.HasExited){throw "Watcher exited prematurely: $($p.ExitCode)"}
        $rules=$null
        if(Test-Path -LiteralPath "$watchJournal\journal-v1.json"){try{$rules=(Journal $watchJournal).Rules}catch{}}
    }until($rules.Count -gt 0 -or [DateTime]::UtcNow -gt $deadline)
    if($rules.Count -eq 0){throw 'Watch baseline was not written'}
    TextFile "$watch\пачка.csv" ("name,city"+$nl)
    Start-Sleep -Milliseconds 1100
    [IO.File]::AppendAllText("$watch\пачка.csv","Анна,Курган"+$nl,$utf8)
    Start-Sleep -Milliseconds 750
    if(Test-Path -LiteralPath "$watch\Done\пачка.json"){throw 'Published partial source before settling'}
    if(!$p.WaitForExit(16000)){throw 'Watcher failed to exit'}
    if($p.ExitCode -ne 0){throw 'Watcher process failed'}
}finally{if(!$p.HasExited){Stop-Process -Id $p.Id}}
if(Test-Path -LiteralPath "$watch\Done\old.json"){throw 'Initial baseline processed'}
if(([IO.File]::ReadAllText("$watch\Done\пачка.json")|ConvertFrom-Json).name -ne 'Анна'){throw 'Settled output incorrect'}
TextFile "$watch\пачка.csv" ("name,city"+$nl+"Пётр,Москва"+$nl)
TextFile "$watch\offline.csv" ("name,city"+$nl+"Ирина,Тюмень"+$nl)
RunApp @('--queue-watch-test',$watchJournal,$watch,'csv-to-json','8')
if(([IO.File]::ReadAllText("$watch\Done\пачка (2).json")|ConvertFrom-Json).name -ne 'Пётр'){throw 'Same path replacement missing'}
if(([IO.File]::ReadAllText("$watch\Done\offline.json")|ConvertFrom-Json).city -ne 'Тюмень'){throw 'Offline arrival missing'}
if(@(Get-ChildItem -LiteralPath "$watch\Done" -Filter '*.json' -File).Count -ne 3){throw 'Watch output loop or count mismatch'}
$j=Journal $watchJournal
if($j.Jobs.Count -ne 3 -or @($j.Jobs|Where-Object {$_.Phase -ne 4}).Count -ne 0){throw 'Watch journal mismatch'}
Write-Host 'PASS actual watch settling and restart: offline arrival, same-path replacement, unique outputs, no loops'

