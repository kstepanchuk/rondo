[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$OutputDir,
    [Parameter(Mandatory=$true)][string]$BloodExe,
    [string]$BloodNoticesDir
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if(!$BloodNoticesDir){
    $exe=(Get-Command $BloodExe -CommandType Application).Source
    $BloodNoticesDir=Split-Path (Split-Path $exe -Parent) -Parent
}
$required=@(
    @((Join-Path $root 'LICENSE'),'LICENSE'),
    @((Join-Path $PSScriptRoot 'LICENSE-Sweetch.txt'),'LICENSE-Sweetch.txt'),
    @((Join-Path $PSScriptRoot 'THIRD-PARTY-NOTICES.md'),'THIRD-PARTY-NOTICES.md'),
    @((Join-Path $PSScriptRoot 'README.md'),'README.md'),
    @((Join-Path $BloodNoticesDir 'LICENSE'),'LICENSE-Blood.txt'),
    @((Join-Path $BloodNoticesDir 'THIRD-PARTY-NOTICES.md'),'THIRD-PARTY-NOTICES-Blood.md'),
    @((Join-Path $BloodNoticesDir 'UNICODE-LICENSE.txt'),'UNICODE-LICENSE.txt'),
    @((Join-Path $root 'BloodCore\package.lock'),'package.lock')
)
foreach($entry in $required){
    if(!(Test-Path -LiteralPath $entry[0] -PathType Leaf) -or (Get-Item -LiteralPath $entry[0]).Length -eq 0){
        throw "Required notice or pinned lock missing: $($entry[0]). Set -BloodNoticesDir to the exact Blood installation notices directory."
    }
}
foreach($entry in $required){Copy-Item -LiteralPath $entry[0] -Destination (Join-Path $OutputDir $entry[1]) -Force}
foreach($entry in $required){
    if((Get-FileHash -LiteralPath $entry[0]).Hash -ne (Get-FileHash -LiteralPath (Join-Path $OutputDir $entry[1])).Hash){
        throw "Notice verification failed: $($entry[1])"
    }
}
Write-Host "Verified $($required.Count) required root notices and pinned package lock."

