$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\chocolateyinstall.ps1' = @{
            '(?i)(\s*url\s*=).*' = "`${1} '$($Latest.Url32)'"
            '(?i)(\s*checksum\s*=).*' = "`${1} '$($Latest.Checksum32)'"
        }
    }
}

function global:au_GetLatest {
    $LatestReleasePage = Invoke-WebRequest -UseBasicParsing `
            -Uri 'https://raw.githubusercontent.com/EricZimmerman/ericzimmerman.github.io/refs/heads/master/docs/index.md'
    if ($LatestReleasePage.Content -notmatch '(?im)^\|[^|\r\n]*\bSBECmd\b[^|\r\n]*\|[^|\r\n]*?&vert;\s*\[([\d.]+)\]\((https://download\.ericzimmermanstools\.com/net(?:10)?/SBECmd\.zip)\)') {
        throw "Unable to find tool info"
    }

    @{
        Version = $Matches[1]
        URL32 = $Matches[2]
    }
}

Update-Package -ChecksumFor '32'
