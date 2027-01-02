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
    # These original vendor URLs have changed or disappeared. Extract only the
    # recorded ZIP from the historical package and enforce the committed SHA256.
    $sourceVersion = @{timeapp='1.3.2.4'; xwfim='2.1.0.2'}[$Package]
    if ($sourceVersion) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $source = [IO.Path]::GetTempFileName()
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "https://community.chocolatey.org/api/v2/package/$Package/$sourceVersion" -OutFile $source
            $zip = [IO.Compression.ZipFile]::OpenRead($source)
            try {
                $entry = $zip.GetEntry("tools/$payload")
                if (-not $entry) { throw 'Missing historical payload' }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, "$PWD/tools/$payload", $true)
            } finally { $zip.Dispose() }
        } finally { Remove-Item $source -Force }
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile "tools/$payload"
    }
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
