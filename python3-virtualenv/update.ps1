$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\chocolateyinstall.ps1' = @{
            '(?m)^(\$SoftwareVersion\s*=).*' = "`$1 '$($Latest.SoftwareVersion)'"
            '(?m)^(\$MinimumPython\s*=).*' = "`$1 '$($Latest.MinimumPython)'"
        }
        '.\python3-virtualenv.nuspec' = @{
            '(?i)(<dependency id="python3" version=")[^"]+' = "`${1}$($Latest.MinimumPython)"
        }
    }
}

function global:au_GetLatest {
    $pypi = Invoke-RestMethod -Uri 'https://pypi.org/pypi/virtualenv/json'
    $version = [string]$pypi.info.version
    $requires = [string]$pypi.info.requires_python
    if ($version -notmatch '^\d+(?:\.\d+){1,3}$') { throw "Review non-numeric PyPI version $version" }
    if ($requires -notmatch '^>=(\d+\.\d+(?:\.\d+)?)$') { throw "Review complex Python requirement $requires" }
    @{
        Version = $version
        SoftwareVersion = $version
        MinimumPython = $Matches[1]
    }
}

Update-Package -ChecksumFor 'none'
