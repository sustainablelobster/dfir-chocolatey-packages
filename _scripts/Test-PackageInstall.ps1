[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*$')]
    [string]$Package,

    [Parameter(Mandatory)]
    [ValidateSet('fresh', 'upgrade')]
    [string]$Mode,

    [Parameter(Mandatory)]
    [string]$SmokeTest,

    [Parameter(Mandatory)]
    [string]$CandidateDirectory
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$smoke = (Resolve-Path $SmokeTest).Path
$community = 'https://community.chocolatey.org/api/v2/'

function Invoke-Choco {
    & choco.exe @args
    if ($LASTEXITCODE -ne 0) {
        throw "Chocolatey failed with exit code $LASTEXITCODE"
    }
}

function Get-InstalledVersion {
    $list = & choco.exe list $Package --exact --limit-output
    if ($LASTEXITCODE -ne 0) { throw 'Could not list installed packages' }
    $record = @($list | Where-Object { $_ -match "^$([regex]::Escape($Package))\|" })
    if ($record.Count -gt 1) { throw "Multiple installed versions of $Package" }
    if ($record.Count -eq 1) { return ($record[0] -split '\|', 2)[1] }
}

if (Get-InstalledVersion) { throw "$Package is already installed; use a fresh test runner" }
$dir = (Resolve-Path $CandidateDirectory).Path
$manifest = Get-Content -LiteralPath (Join-Path $dir 'candidate.json') -Raw | ConvertFrom-Json
if ($manifest.package -ne $Package -or $manifest.sourceCommit -ne $env:GITHUB_SHA) {
    throw 'Candidate manifest does not match the requested package or workflow commit'
}
$packages = @(Get-ChildItem -LiteralPath $dir -File -Filter '*.nupkg')
if ($packages.Count -ne 1 -or $packages[0].Name -ne $manifest.archive) {
    throw 'Unexpected candidate archive'
}
$candidate = $packages[0]
$candidateVersion = [string]$manifest.version
$candidateHash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash
if ($candidateHash -ne $manifest.sha256) { throw 'Candidate artifact checksum mismatch' }

# Explicit version and source, then verify the installed nupkg bytes.
$localSource = $candidate.DirectoryName
$source = "$localSource;$community"
Write-Host "Candidate: $Package $candidateVersion SHA256 $candidateHash"

if ($Mode -eq 'upgrade') {
    # The latest committed version may still be in moderation. Test upgrading from
    # the newest public approved version older than the candidate, not an unlisted build.
    $available = & choco.exe search $Package --exact --all-versions --limit-output "--source=$community"
    if ($LASTEXITCODE -ne 0) { throw 'Could not locate approved upgrade baseline' }
    $versions = @($available | Where-Object { $_ -match "^$([regex]::Escape($Package))\|[0-9.]+$" } |
        ForEach-Object { [version](($_ -split '\|', 2)[1]) } |
        Where-Object { $_ -lt [version]$candidateVersion } | Sort-Object -Descending)
    if ($versions.Count -eq 0) { throw 'No approved previous version available for upgrade test' }
    $previousVersion = $versions[0].ToString()
    Invoke-Choco install $Package "--version=$previousVersion" "--source=$community" --yes --no-progress
    if ((Get-InstalledVersion) -ne $previousVersion) {
        throw "Baseline install did not produce $previousVersion"
    }
    Invoke-Choco upgrade $Package "--version=$candidateVersion" "--source=$source" --yes --no-progress
} else {
    Invoke-Choco install $Package "--version=$candidateVersion" "--source=$source" --yes --no-progress
}

if ((Get-InstalledVersion) -ne $candidateVersion) {
    throw "Installed package version does not match $candidateVersion"
}
$installedNupkg = Join-Path $env:ChocolateyInstall "lib\$Package\$Package.nupkg"
if (-not (Test-Path -LiteralPath $installedNupkg)) {
    throw "Cannot verify the installed package archive: $installedNupkg"
}
$installedHash = (Get-FileHash -LiteralPath $installedNupkg -Algorithm SHA256).Hash
if ($installedHash -ne $candidateHash) {
    throw 'Installed nupkg does not match the candidate built from this branch'
}

& $smoke -Package $Package
Invoke-Choco uninstall $Package --yes --no-progress
if (Get-InstalledVersion) { throw "$Package is still installed after uninstall" }
& $smoke -Package $Package -Uninstall
Write-Host "PASS: $Mode installation, exact archive verification, smoke test and uninstall"
