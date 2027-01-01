$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\VERIFICATION.txt' = @{
            '(?i)(\s+URL:).*'      = "`${1} $($Latest.URL64)"
            '(?i)(\s+SHA256:).*' = "`${1} $($Latest.Checksum64)"
        }
    }
}

function global:au_GetLatest {
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/abrignoni/ALEAPP/releases/latest' -Headers @{ 'User-Agent' = 'dfir-chocolatey-packages' }
    if ($release.tag_name -notmatch '^v?(\d+(?:\.\d+){1,3})$') {
        throw "Unexpected release tag: $($release.tag_name)"
    }
    $version = $Matches[1]
    $pattern = '^ALEAPP-' + [regex]::Escape($version) + '-windows-x64-portable\.zip$'
    $assets = @($release.assets | Where-Object { $_.name -match $pattern })
    if ($assets.Count -ne 1) { throw "Expected exactly one Windows x64 portable release asset" }
    $asset = $assets[0]
    if ($asset.browser_download_url -notmatch '^https://github\.com/abrignoni/ALEAPP/releases/download/') {
        throw 'Unexpected download origin'
    }
    if ($asset.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw 'Release asset SHA256 digest is unavailable' }
    @{
        Version = $version
        URL64 = $asset.browser_download_url
        ExpectedSHA256 = $Matches[1]
    }
}
function global:au_BeforeUpdate {
    Get-RemoteFiles -NoSuffix -FilenameBase 'aleappGUI_Windows' -Purge
    if ($Latest.Checksum64 -ne $Latest.ExpectedSHA256) {
        throw 'Downloaded Windows ZIP does not match the upstream release digest'
    }
}

Update-Package -ChecksumFor 'none'