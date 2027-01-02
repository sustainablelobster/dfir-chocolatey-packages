$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    $replacements = @{}
    foreach ($dependency in $Latest.Dependencies) {
        $id = [regex]::Escape($dependency.Id)
        $replacements["(?im)(<dependency\s+id=`"$id`"\s+version=`")[^`"]+(`")"] = "`${1}$($dependency.Version)`${2}"
    }
    @{ '.\ericzimmermantools.nuspec' = $replacements }
}

function global:au_GetLatest {
    $metadata = ([xml](Get-Content -LiteralPath '.\ericzimmermantools.nuspec' -Raw)).package.metadata
    $dependencies = @($metadata.dependencies.dependency)
    if (-not $dependencies.Count) { throw 'Missing metapackage dependencies' }
    $latestDependencies = @()
    $changed = $false
    foreach ($dependency in $dependencies) {
        $id = [string]$dependency.id
        if ($id -notmatch '^[a-z0-9][a-z0-9.-]*$') { throw "Invalid dependency ID $id" }
        # Chocolatey's public stable feed, not the committed nuspec of a
        # package which might still be in moderation.
        $output = @(& choco.exe search $id --exact --limit-output --source=https://community.chocolatey.org/api/v2/)
        if ($LASTEXITCODE -ne 0) { throw "Public package lookup failed for $id" }
        $pattern = '^' + [regex]::Escape($id) + '\|([0-9]+(?:\.[0-9]+){1,3})$'
        $records = @($output | Where-Object { $_ -match $pattern })
        if ($records.Count -ne 1) { throw "Could not identify exactly one public stable version of $id" }
        $record = [regex]::Match([string]$records[0], $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if (-not $record.Success) { throw "Invalid public version record for $id" }
        $latest = [version]$record.Groups[1].Value
        $minimum = [version]([string]$dependency.version)
        if ($latest -lt $minimum) { throw "$id public version $latest is older than required $minimum" }
        if ($latest -gt $minimum) { $changed = $true }
        $latestDependencies += @{ Id = $id; Version = $latest.ToString() }
    }
    $version = [version]([string]$metadata.version)
    if ($changed) {
        if ($version.Revision -lt 0) { throw 'Expected a four-part metapackage version' }
        $version = [version]::new($version.Major, $version.Minor, $version.Build, ($version.Revision + 1))
    }
    @{ Version = $version.ToString(); Dependencies = $latestDependencies }
}

Update-Package -ChecksumFor 'none'
