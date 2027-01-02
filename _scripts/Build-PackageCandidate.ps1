[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*$')]
    [string]$Package,

    [Parameter(Mandatory)]
    [string]$OutputDirectory,
    [switch]$Discover,
    [ValidatePattern('^\d+(\.\d+){1,3}$')]
    [string]$Revision
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$repo = Split-Path -Parent $PSScriptRoot
$packageDir = Join-Path $repo $Package
$nuspec = Join-Path $packageDir "$Package.nuspec"
$outputDir = New-Item -ItemType Directory -Path $OutputDirectory -Force
$previousVersion = [string](([xml](Get-Content -LiteralPath $nuspec -Raw)).package.metadata.version)

# Build once, with no publishing. Force ensures sources and binary payload are exercised.
$env:au_Push = 'false'
$global:au_Force = -not $Discover
if ($Revision) {
    if ([version]$Revision -le [version]$previousVersion) { throw 'Revision must increase the package version' }
    $global:au_Version = $Revision
}
$global:au_Root = $repo
$global:au_NoPlugins = $true
Push-Location $packageDir
try {
    Get-ChildItem -File -Filter '*.nupkg' | Remove-Item -Force
    if (Test-Path .\update.ps1) {
        $output = @(& .\update.ps1)
        $output | Out-Host
        $result = @($output | Where-Object { $_ -and $_.PSObject.Properties['Updated'] })
        if ($result.Count -ne 1 -or $result[0].Error) { throw "AU failed for $Package" }
        if (-not $result[0].Updated) {
            if (-not $Discover) { throw "AU did not build $Package" }
            if ($Package -notmatch '^(aleapp|ileapp)(-gui)?$') {
                @{package=$Package; unchanged=$true} | ConvertTo-Json |
                    Set-Content "$OutputDirectory/candidate.json" -Encoding UTF8
                return
            }
            # The companion may have changed. Build the current version for coexistence only.
            $global:au_Force = $true
            $global:au_Version = $previousVersion
            $companionOutput = @(& .\update.ps1)
            $companionOutput | Out-Host
            $companion = @($companionOutput | Where-Object { $_ -and $_.PSObject.Properties['Updated'] })
            if ($companion.Count -ne 1 -or $companion[0].Error -or -not $companion[0].Updated) {
                throw "AU failed to build unchanged companion $Package"
            }
            $testOnly = $true
        }
    } else {
        if ($Discover) { throw 'Manual package in automatic discovery' }
        & "$PSScriptRoot/Build-ManualPackage.ps1" -Package $Package -Version $Revision
    }
    $packages = @(Get-ChildItem -File -Filter '*.nupkg')
    if ($packages.Count -ne 1) { throw "Expected exactly one newly built nupkg, got $($packages.Count)" }
    $candidate = $packages[0]
    $version = [string](([xml](Get-Content -LiteralPath $nuspec -Raw)).package.metadata.version)
    if ($Revision -and $version -ne $Revision) { throw "AU produced $version instead of $Revision" }
    if ($testOnly -and $version -ne $previousVersion) {
        throw "Unchanged companion version changed from $previousVersion to $version"
    }
    if ($Discover -and -not $testOnly -and [version]$version -le [version]$previousVersion) {
        throw 'Discovery must increase version'
    }
    $metadata = New-Item -ItemType Directory -Force -Path "$OutputDirectory/metadata"
    foreach ($name in @("$Package.nuspec", 'tools/VERIFICATION.txt', 'tools/chocolateyinstall.ps1')) {
        if (Test-Path $name) { Copy-Item $name $metadata.FullName }
    }
    $hash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash
    Copy-Item -LiteralPath $candidate.FullName -Destination $outputDir.FullName
    [ordered]@{
        unchanged = [bool]$testOnly
        package = $Package
        version = $version
        previousVersion = $previousVersion
        archive = $candidate.Name
        sha256 = $hash
        sourceCommit = $env:GITHUB_SHA
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $outputDir.FullName 'candidate.json') -Encoding UTF8
    Write-Host "Candidate: $Package $version SHA256 $hash"
} finally {
    Pop-Location
}
