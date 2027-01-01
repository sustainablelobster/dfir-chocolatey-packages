$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\chocolateyinstall.ps1' = @{
            '(?m)^(\$SoftwareVersion\s*=).*' = "`$1 '$($Latest.SoftwareVersion)'"
            '(?m)^(\$DownloadUrl\s*=).*' = "`$1 '$($Latest.URL32)'"
            '(?m)^(\$Sha256\s*=).*' = "`$1 '$($Latest.Checksum32)'"
        }
    }
}

function global:au_GetLatest {
    $page = Invoke-WebRequest -UseBasicParsing -Uri 'https://www.digital-detective.net/dcode/'
    $versions = @([regex]::Matches($page.Content, 'DCode-x86-EN-([\d.]+)\.exe') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $urls = @($page.Links.href | Where-Object { $_ -match '^https://www\.digital-detective\.net/download/download\.php\?downcode=[a-zA-Z0-9]+$' } | Select-Object -Unique)
    $hashes = @([regex]::Matches($page.Content, 'SHA256\s*:\s*([0-9a-fA-F]{64})') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    if ($versions.Count -ne 1 -or $urls.Count -ne 1 -or $hashes.Count -ne 1) { throw 'Cannot unambiguously determine official DCode release, download and installer checksum' }
    @{
        Version = $versions[0]
        SoftwareVersion = $versions[0]
        URL32 = $urls[0]
        InstallerSha256 = $hashes[0]
    }
}

function global:au_BeforeUpdate {
    # The vendor redirect has historically defeated AU's generic downloader.
    # Download the actual archive ourselves, validate its contents, and calculate SHA-256.
    $path = Join-Path $env:TEMP ("dcode-" + [guid]::NewGuid().ToString() + '.zip')
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $Latest.URL32 -OutFile $path -UserAgent 'Mozilla/5.0'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($path)
        try {
            $expected = "DCode-x86-EN-$($Latest.SoftwareVersion).exe"
            if ($zip.Entries.Count -ne 1 -or $zip.Entries[0].FullName -ne $expected) { throw "Official archive does not contain exactly $expected" }
            $stream = $zip.Entries[0].Open()
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $actual = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-','') }
            finally { $stream.Dispose(); $sha.Dispose() }
            if ($actual -ne $Latest.InstallerSha256) { throw "Vendor-published installer SHA256 mismatch: $actual" }
            Write-Host "Vendor installer SHA256 verified: $actual"
        } finally { $zip.Dispose() }
        $Latest.Checksum32 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($Latest.Checksum32 -notmatch '^[0-9a-fA-F]{64}$') { throw 'Missing DCode archive checksum' }
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
}

# au_BeforeUpdate above supplies the verified checksum instead of AU's downloader.
Update-Package -ChecksumFor 'none'
