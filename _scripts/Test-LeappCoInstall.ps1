[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('aleapp', 'ileapp')]
    [string]$Family,
    [Parameter(Mandatory)]
    [string]$CandidateDirectory
)

$ErrorActionPreference = 'Stop'
$community = 'https://community.chocolatey.org/api/v2/'
$smoke = Join-Path $PSScriptRoot 'Smoke-Leapp.ps1'
$ids = @($Family, "$Family-gui")

function Invoke-Choco {
    & choco.exe @args
    if ($LASTEXITCODE -ne 0) { throw "Chocolatey exit $LASTEXITCODE" }
}
foreach ($id in $ids) {
    $dir = Join-Path $CandidateDirectory $id
    $manifest = Get-Content -LiteralPath (Join-Path $dir 'candidate.json') -Raw | ConvertFrom-Json
    if ($manifest.package -ne $id -or $manifest.sourceCommit -ne $env:GITHUB_SHA) { throw 'Unexpected candidate manifest' }
    $archive = @(Get-ChildItem -LiteralPath $dir -File -Filter '*.nupkg')
    if ($archive.Count -ne 1 -or $archive[0].Name -ne $manifest.archive) { throw 'Unexpected package artifact' }
    if ((Get-FileHash -LiteralPath $archive[0].FullName -Algorithm SHA256).Hash -ne $manifest.sha256) { throw 'Candidate archive checksum mismatch' }
    Invoke-Choco install $id "--version=$($manifest.version)" "--source=$dir;$community" --yes --no-progress
    $installed = Join-Path $env:ChocolateyInstall "lib\$id\$id.nupkg"
    if ((Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash -ne $manifest.sha256) { throw 'Wrong installed package archive' }
}
# Both historical commands must operate while both packages coexist.
foreach ($id in $ids) { & $smoke -Package $id }

# Removing the legacy GUI package must not remove or break the CLI package.
Invoke-Choco uninstall "$Family-gui" --yes --no-progress
& $smoke -Package "$Family-gui" -Uninstall
& $smoke -Package $Family
Invoke-Choco uninstall $Family --yes --no-progress
& $smoke -Package $Family -Uninstall
Write-Host "PASS: $Family CLI and legacy GUI coexist without shim collisions"
