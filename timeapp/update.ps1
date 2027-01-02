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
    $rows = @([regex]::Matches([string]$page.Content, '(?im)^\|[^|\r\n]*\bTimeApp\b[^|\r\n]*\|[^|\r\n]*?&vert;\s*\[(\d+\.\d+\.\d+)\]\((https://download\.ericzimmermanstools\.com/net(?:10)?/TimeApp\.zip)\)'))
    if ($rows.Count -ne 1) { throw 'Expected exactly one official .NET 10 TimeApp release' }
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
    $zipPath = (Resolve-Path -LiteralPath '.\tools\TimeApp.zip').Path
    $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
    $tempExe = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString() + '.exe')
    try {
        $entry = @($zip.Entries | Where-Object FullName -CEQ 'TimeApp.exe')
        if ($entry.Count -ne 1) { throw 'Unexpected TimeApp archive layout' }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry[0], $tempExe)
        $productVersion = (Get-Item -LiteralPath $tempExe).VersionInfo.ProductVersion
        if ($productVersion -notmatch ('^' + [regex]::Escape($Latest.SoftwareVersion) + '(?:\.0)?$')) {
            throw "Official TimeApp download version $productVersion does not match $($Latest.SoftwareVersion)"
        }
        $license = [string](Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/EricZimmerman/timeapp/master/LICENSE').Content
        $committedLicense = Get-Content -LiteralPath '.\tools\LICENSE.txt' -Raw
        if ($license.Replace("`r`n", "`n").Trim() -cne $committedLicense.Replace("`r`n", "`n").Trim()) {
            throw 'TimeApp license has changed; review redistribution terms before updating'
        }
    } finally {
        $zip.Dispose()
        if (Test-Path -LiteralPath $tempExe) { Remove-Item -LiteralPath $tempExe -Force }
    }
}

Update-Package -ChecksumFor 'none'
