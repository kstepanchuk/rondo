[CmdletBinding()]
param(
    [string]$BloodExe = 'blood.exe',
    [Parameter(Mandatory=$true)][string]$Output
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$BloodExe=(Get-Command $BloodExe -CommandType Application -ErrorAction Stop).Source
$Output=[IO.Path]::GetFullPath($Output)
$version=((& $BloodExe --version) -join [Environment]::NewLine).Trim()
if($LASTEXITCODE -ne 0 -or $version -notmatch '^blood 0\.0\.30(?:\s|$)'){throw "Blood 0.0.30 is required; found: $version"}
Write-Host $version
$lock=Join-Path $root 'BloodCore\package.lock'
if(!(Test-Path -LiteralPath $lock -PathType Leaf)){throw 'Pinned BloodCore/package.lock missing'}
$hash=(Get-FileHash -LiteralPath $lock -Algorithm SHA256).Hash
$env:BLOOD_CPU='x86-64'
New-Item -ItemType Directory -Force (Split-Path $Output -Parent)|Out-Null
Push-Location (Join-Path $root 'BloodCore')
try{
    # A fresh workspace needs verified package receipts even with a committed lock.
    & $BloodExe --frozen pkg fetch
    if($LASTEXITCODE -ne 0){throw "Blood frozen pkg fetch failed"}
    if((Get-FileHash -LiteralPath $lock -Algorithm SHA256).Hash -ne $hash){throw "Blood frozen pkg fetch changed package.lock"}
    # All operations use the existing committed lock, never an implicit dependency update.
    foreach($verb in @('check','test','lint')){
        & $BloodExe --frozen $verb
        if($LASTEXITCODE -ne 0){throw "Blood frozen $verb failed"}
        if((Get-FileHash -LiteralPath $lock -Algorithm SHA256).Hash -ne $hash){throw "Blood frozen $verb changed package.lock"}
    }
    & $BloodExe --frozen build rondocore.main -o $Output
    if($LASTEXITCODE -ne 0){throw 'Blood frozen build failed'}
    if((Get-FileHash -LiteralPath $lock -Algorithm SHA256).Hash -ne $hash){throw 'Blood frozen build changed package.lock'}
    $coreVersion=((& $Output --version) -join [Environment]::NewLine).Trim()
    if($LASTEXITCODE -ne 0 -or $coreVersion -notmatch '^rondo-blood-core .+\(Blood 0\.0\.30\)$'){throw "Unexpected helper version: $coreVersion"}
    Write-Host $coreVersion
    Write-Host "Verified unchanged package.lock SHA256: $hash"
}finally{Pop-Location}