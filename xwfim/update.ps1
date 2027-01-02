$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\VERIFICATION.txt' = @{
            '(?im)(^\s*URL:).*' = "`${1} $($Latest.URL32)"
            '(?im)(^\s*SHA256:).*' = "`${1} $($Latest.Checksum32)"
        }
    }
}

function global:au_GetLatest {
    $page = Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/EricZimmerman/ericzimmerman.github.io/refs/heads/master/docs/index.md'
    $rows = @([regex]::Matches([string]$page.Content, '(?im)^\|[^|\r\n]*\bXWFIM\b[^|\r\n]*\|[^|\r\n]*?&vert;\s*\[(\d+\.\d+\.\d+)\]\((https://download\.ericzimmermanstools\.com/net(?:10)?/XWFIM\.zip)\)'))
    if ($rows.Count -ne 1) { throw 'Expected exactly one official .NET 10 XWFIM release' }
    $version = $rows[0].Groups[1].Value
    @{
        Version = $version
        SoftwareVersion = $version
        URL32 = $rows[0].Groups[2].Value
    }
}

function global:au_BeforeUpdate {
    Get-RemoteFiles -NoSuffix -Purge
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipPath = (Resolve-Path -LiteralPath '.\tools\XWFIM.zip').Path
    $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
    $tempExe = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString() + '.exe')
    try {
        $entry = @($zip.Entries | Where-Object FullName -CEQ 'XWFIM/XWFIM.exe')
        if ($entry.Count -ne 1) { throw 'Unexpected XWFIM archive layout' }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry[0], $tempExe)
        $productVersion = (Get-Item -LiteralPath $tempExe).VersionInfo.ProductVersion
        if ($productVersion -notmatch ('^' + [regex]::Escape($Latest.SoftwareVersion) + '(?:\.0)?$')) {
            throw "Official XWFIM download version $productVersion does not match $($Latest.SoftwareVersion)"
        }
        $licenseEntry = @($zip.Entries | Where-Object FullName -CEQ 'XWFIM/LICENSE.txt')
        if ($licenseEntry.Count -ne 1) { throw 'Missing upstream XWFIM license' }
        $reader = [IO.StreamReader]::new($licenseEntry[0].Open())
        try { $license = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $committedLicense = Get-Content -LiteralPath '.\tools\LICENSE.txt' -Raw
        if ($license.Replace("`r`n", "`n").Trim() -cne $committedLicense.Replace("`r`n", "`n").Trim()) {
            throw 'XWFIM license has changed; review redistribution terms before updating'
        }
    } finally {
        $zip.Dispose()
        if (Test-Path -LiteralPath $tempExe) { Remove-Item -LiteralPath $tempExe -Force }
    }
}

Update-Package -ChecksumFor 'none'
