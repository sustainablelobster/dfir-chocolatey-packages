[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*$')]
    [string]$Package,

    [Parameter(Mandatory)]
    [ValidateSet('fresh', 'upgrade')]
    [string]$Mode,

    [Parameter(Mandatory)]
    [string]$SmokeTest
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = Split-Path -Parent $PSScriptRoot
$packageDir = Join-Path $repo $Package
$nuspec = Join-Path $packageDir "$Package.nuspec"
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

function Get-NuspecVersion {
    return [string](([xml](Get-Content -LiteralPath $nuspec -Raw)).package.metadata.version)
}

if (Get-InstalledVersion) { throw "$Package is already installed; use a fresh test runner" }
$previousVersion = Get-NuspecVersion
$env:au_Push = 'false'
$global:au_Force = $true
$global:au_Root = $repo
$global:au_NoPlugins = $true

# Build the candidate from this branch, not a package pulled from the public feed.
Push-Location $packageDir
try {
    Get-ChildItem -File -Filter '*.nupkg' | Remove-Item -Force
    $output = @(& .\update.ps1)
    $output | Out-Host
    $result = @($output | Where-Object { $_ -and $_.PSObject.Properties['Updated'] })
    if ($result.Count -ne 1 -or $result[0].Error -or -not $result[0].Updated) {
        throw "AU did not successfully build $Package"
    }

    $packages = @(Get-ChildItem -File -Filter '*.nupkg')
    if ($packages.Count -ne 1) { throw "Expected exactly one newly built nupkg, got $($packages.Count)" }
    $candidate = $packages[0]
    $candidateVersion = Get-NuspecVersion
    $candidateHash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash
} finally {
    Pop-Location
}

# Explicit version and source, then verify the installed nupkg bytes.
$localSource = $candidate.DirectoryName
$source = "$localSource;$community"
Write-Host "Candidate: $Package $candidateVersion SHA256 $candidateHash"

if ($Mode -eq 'upgrade') {
    if ($previousVersion -eq $candidateVersion) {
        throw 'Candidate and published baseline have identical versions; upgrade cannot be verified'
    }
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

& $smoke
Invoke-Choco uninstall $Package --yes --no-progress
if (Get-InstalledVersion) { throw "$Package is still installed after uninstall" }
& $smoke -Uninstall
Write-Host "PASS: $Mode installation, exact archive verification, smoke test and uninstall"
