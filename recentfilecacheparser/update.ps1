$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\VERIFICATION.txt' = @{
            '(?i)(\s*URL:).*' = "`${1} $($Latest.URL32)"
            '(?i)(\s*SHA256:).*' = "`${1} $($Latest.Checksum32)"
        }
    }
}

function global:au_GetLatest {
    $LatestReleasePage = Invoke-WebRequest -UseBasicParsing `
            -Uri 'https://raw.githubusercontent.com/EricZimmerman/ericzimmerman.github.io/refs/heads/master/docs/index.md'
    if ($LatestReleasePage.Content -notmatch '(?im)^\|[^|\r\n]*\bRecentFileCacheParser\b[^|\r\n]*\|[^|\r\n]*?&vert;\s*\[([\d.]+)\]\((https://download\.ericzimmermanstools\.com/net(?:10)?/RecentFileCacheParser\.zip)\)') {
        throw "Unable to find tool info"
    }

    @{
        Version = $Matches[1]
        URL32 = $Matches[2]
    }
}

function global:au_BeforeUpdate {
    Get-RemoteFiles -NoSuffix -Purge
}

Update-Package -ChecksumFor 'none'
