[CmdletBinding()]
param([string]$OutputDir=(Join-Path $PSScriptRoot '..\dist-blood-windows'),[string]$Cache=(Join-Path $env:LOCALAPPDATA 'RondoWindowsEngineCache'),[switch]$WithOffice,[string]$SevenZip=(Join-Path $env:ProgramFiles '7-Zip\7z.exe'))
$ErrorActionPreference='Stop'
$OutputDir=[IO.Path]::GetFullPath($OutputDir)
if(!(Test-Path -LiteralPath $SevenZip)){throw 'Build-only prerequisite: install 7-Zip or supply -SevenZip.'}
New-Item -ItemType Directory -Force $Cache,$OutputDir | Out-Null
$items=@(
@('ffmpeg.7z','https://github.com/GyanD/codexffmpeg/releases/download/9.1/ffmpeg-9.1-full_build.7z','1a86f2c8b51b4990ae9a0b0f8bd4f345f5c79389d293ac3fda128a58ec507b16'),
@('pandoc.zip','https://github.com/jgm/pandoc/releases/download/3.15/pandoc-3.15-windows-x86_64.zip','e2a4ef90759932b574f4e4afcf624b7f8b9b14cbba8744e86266a9096d351247'),
@('7zip.7z','https://github.com/ip7z/7zip/releases/download/26.07/7z2607-extra.7z','085ccc68e773f0ab98de0cd67460f1cc942c43302182e1c03f2b909de7886f4b'),
@('poppler.zip','https://github.com/oschwartz10612/poppler-windows/releases/download/v26.09.0-0/Release-26.09.0-0.zip','7a6f256a0ddf7536182246a5733331bf4677cbcc34f4663774947ad34556c8d0'),
@('qpdf.zip','https://github.com/qpdf/qpdf/releases/download/v12.4.4/qpdf-12.4.4-msvc64.zip','1923ff288877af3ed67dcf3cfa2ef17eebb7e7b230f6775beeb2aa85dbd6cdad'))
function Verified([string]$file,[string]$url,[string]$hash){
    if(!(Test-Path -LiteralPath $file)){
        & curl.exe -fL --retry 2 -sS $url -o $file
        if($LASTEXITCODE -ne 0){throw "Download failed: $url"}
    }
    if((Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant() -ne $hash){throw "SHA256 mismatch: $file"}
}
$stage=Join-Path $Cache ('extract-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $stage | Out-Null
foreach($item in $items){
    $file=Join-Path $Cache $item[0];Verified $file $item[1] $item[2]
    $sub=[IO.Path]::GetFileNameWithoutExtension($item[0]);$out=Join-Path $stage $sub
    New-Item -ItemType Directory -Force $out | Out-Null
    & $SevenZip x -y -bd "-o$out" $file | Out-Null
    if($LASTEXITCODE -ne 0){throw "Extraction failed: $file"}
}
$dest=Join-Path $OutputDir 'tools'
foreach($n in @('ffmpeg','pandoc','7zip','poppler','qpdf')){New-Item -ItemType Directory -Force (Join-Path $dest $n)|Out-Null}
$ff=Join-Path $stage 'ffmpeg\ffmpeg-9.1-full_build'
Copy-Item "$ff\bin\ffmpeg.exe","$ff\bin\ffprobe.exe","$ff\LICENSE" "$dest\ffmpeg"
Copy-Item "$stage\pandoc\pandoc-3.15\*" "$dest\pandoc"
Copy-Item "$stage\7zip\x64\*","$stage\7zip\License.txt","$stage\7zip\readme.txt" "$dest\7zip"
Copy-Item "$stage\poppler\poppler-26.09.0\Library\bin\*" "$dest\poppler"
Copy-Item "$stage\poppler\poppler-26.09.0\Library\share" "$dest\poppler" -Recurse -Force
Copy-Item "$stage\poppler\poppler-26.09.0\share" "$dest\poppler\external-share" -Recurse -Force
Copy-Item "$stage\qpdf\qpdf-12.4.4-msvc64\bin\*" "$dest\qpdf"
Copy-Item "$stage\qpdf\qpdf-12.4.4-msvc64\share" "$dest\qpdf" -Recurse -Force
if($WithOffice){
    $name='LibreOffice_26.8.4_Win_x86-64.msi'
    $msi=Join-Path $Cache $name
    Verified $msi "https://download.documentfoundation.org/libreoffice/stable/26.8.4/win/x86_64/$name" 'ee44cbdb322e78eb730ccc4f6a3363443f71918b8ac7970dd3297a44da4588db'
    $signature=Get-AuthenticodeSignature -LiteralPath $msi
    if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'The Document Foundation'){throw 'LibreOffice signature failed'}
    # MSI administrative image: files under this explicit staging directory, not /i install.
    $out=Join-Path $stage 'libreoffice'
    New-Item -ItemType Directory -Force $out | Out-Null
    $args='/a "'+$msi+'" /qn TARGETDIR="'+$out+'" /l*v "'+(Join-Path $Cache 'office-admin.log')+'"'
    $p=Start-Process -FilePath msiexec.exe -ArgumentList $args -WindowStyle Hidden -Wait -PassThru
    if($p.ExitCode -ne 0){throw "Administrative image failed: $($p.ExitCode)"}
    & robocopy.exe $out "$dest\libreoffice" /E /XF '*.msi' /NFL /NDL /NJH /NJS /NP /R:1 /W:1
    if($LASTEXITCODE -ge 8){throw 'Office copy failed'}
}
Write-Host "Verified private engine bundle, staging retained: $stage"
