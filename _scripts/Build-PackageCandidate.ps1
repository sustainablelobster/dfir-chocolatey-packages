[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9.-]*$')]
    [string]$Package,

    [Parameter(Mandatory)]
    [string]$OutputDirectory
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
$global:au_Force = $true
$global:au_Root = $repo
$global:au_NoPlugins = $true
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
    $version = [string](([xml](Get-Content -LiteralPath $nuspec -Raw)).package.metadata.version)
    $hash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash
    Copy-Item -LiteralPath $candidate.FullName -Destination $outputDir.FullName
    [ordered]@{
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
