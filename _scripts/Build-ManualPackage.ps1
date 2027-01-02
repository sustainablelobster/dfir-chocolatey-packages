# Called from the package directory. Embedded binaries are ignored by Git.
param([string]$Package, [string]$Version)
$ErrorActionPreference = 'Stop'
$payload = @{
    'bulk-extractor' = 'bulk_extractor-1.5.5-windowsinstaller.exe'
    timeapp = 'TimeApp.zip'
    xwfim = 'XWFIM.zip'
}[$Package]
if ($payload) {
    $verification = Get-Content tools/VERIFICATION.txt -Raw
    if ($verification -notmatch 'URL:\s+(https://\S+)') { throw 'Missing payload URL' }
    $url = $Matches[1]
    if ($url.EndsWith('/')) { $url += $payload }
    if ($verification -notmatch 'SHA256:\s+([a-fA-F0-9]{64})\b') { throw 'Missing SHA256' }
    $expected = $Matches[1]
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile "tools/$payload"
    if ((Get-FileHash "tools/$payload").Hash -ne $expected) { throw 'Manual payload checksum mismatch' }
}
if ($Version) {
    $file = Get-Item "$Package.nuspec"
    $xml = [xml](Get-Content $file.FullName -Raw)
    $xml.package.metadata.version = $Version
    $xml.Save($file.FullName)
}
choco pack "$Package.nuspec"
if ($LASTEXITCODE) { throw 'Manual pack failed' }
