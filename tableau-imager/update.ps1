$ErrorActionPreference = 'Stop'
Import-Module -Name 'au'

function global:au_SearchReplace {
    @{
        '.\tools\chocolateyinstall.ps1' = @{
            "(?im)(^\s*url\s*=\s*)'[^']+'" = "`${1}'$($Latest.URL32)'"
            "(?im)(^\s*checksum\s*=\s*)'[^']+'" = "`${1}'$($Latest.Checksum32)'"
        }
    }
}

function global:Convert-TableauVersion([string]$Value) {
    if ($Value -notmatch '^\d+(?:\.\d+){1,3}$') { throw "Invalid version: $Value" }
    $v = [version]$Value
    [version]::new($v.Major, $v.Minor, [Math]::Max(0,$v.Build), [Math]::Max(0,$v.Revision))
}

function global:Get-TableauMsiProperty($Database, [string]$Property) {
    $query = 'SELECT `Value` FROM `Property` WHERE `Property` = ''{0}''' -f $Property
    $view = $Database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $Database, @($query))
    try {
        $null = $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
        if (-not $record) { throw "MSI property $Property missing" }
        try {
            [string]$record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @([int]1))
        } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record) }
    } finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($view) }
}

function global:au_GetLatest {
    $page = Invoke-WebRequest -UseBasicParsing -Uri 'https://digitalintelligence.com/support/knowledgebase/4-ultrablock-ultrabay-write-blockers/docs/177-tableau-imager'
    $pattern = '^https://digitalintelligence\.com/files/setup_tableau_imager_(\d+(?:\.\d+){1,3})\.msi$'
    $links = @($page.Links.href | Where-Object { $_ -match $pattern } | Select-Object -Unique)
    if ($links.Count -ne 1) { throw 'Expected exactly one Tableau Imager MSI on the support page' }
    $url = [string]$links[0]
    $advertised = [regex]::Match($url, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase).Groups[1].Value

    $install = Get-Content -LiteralPath '.\tools\chocolateyinstall.ps1' -Raw
    $oldLink = [regex]::Match($install, "(?im)^\s*url\s*=\s*'https://(?:mimage\.opentext\.com/support/ecm/tableau|digitalintelligence\.com/files)/setup_tableau_imager_(\d+(?:\.\d+){1,3})\.msi'\s*$")
    $oldHash = [regex]::Match($install, "(?im)^\s*checksum\s*=\s*'([a-f0-9]{64})'\s*$")
    if (-not $oldLink.Success -or -not $oldHash.Success) { throw 'Cannot identify the previously verified installer' }
    $previous = Convert-TableauVersion $oldLink.Groups[1].Value
    $proposed = Convert-TableauVersion $advertised
    if ($proposed -lt $previous) { throw 'Support page moved to an older release' }
    $packageVersion = [string](([xml](Get-Content -LiteralPath '.\tableau-imager.nuspec' -Raw)).package.metadata.version)
    $path = Join-Path $env:TEMP ('tableau-' + [guid]::NewGuid().ToString() + '.msi')
    $installer = $database = $null
    try {
        # Inspect a temporary download. Never embed proprietary MSI files.
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $path
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($proposed -eq $previous -and $hash -ne $oldHash.Groups[1].Value) {
            throw 'Existing version MSI changed; review the new bytes before updating'
        }
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.GetType().InvokeMember('OpenDatabase','InvokeMethod',$null,$installer,@($path,[int]0))
        $name = Get-TableauMsiProperty $database 'ProductName'
        $softwareVersion = Get-TableauMsiProperty $database 'ProductVersion'
        if ($name -notmatch '^Tableau (?:Forensic )?Imager\b') { throw "Unexpected MSI product: $name" }
        $actual = Convert-TableauVersion $softwareVersion
        $parts = $advertised.Split('.').Count
        if ($actual.ToString($parts) -ne $proposed.ToString($parts)) {
            throw "MSI ProductVersion $softwareVersion does not match advertised $advertised"
        }
        Write-Host "Verified MSI product: $name $softwareVersion, SHA256 $hash"
        if ($proposed -gt $previous) {
            # Any new payload must be signed by the known software vendor or
            # current distributor; an unsigned/unexpected publisher needs review.
            $signature = Get-AuthenticodeSignature -LiteralPath $path
            if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or
                $signature.SignerCertificate.Subject -notmatch '(?i)\b(?:Tableau|OpenText|Open Text|Guidance Software|Digital Intelligence)\b') {
                throw 'New MSI is unsigned or has an unexpected signer; review before updating'
            }
            $committed = Convert-TableauVersion $packageVersion
            $packageVersion = $softwareVersion
            if ($actual -le $committed) {
                $packageVersion = [version]::new($committed.Major,$committed.Minor,$committed.Build,($committed.Revision + 1)).ToString()
            }
        }
        # The current 20.3 mirror has the same checksum as the existing MSI;
        # leave its committed Chocolatey revision unchanged in discovery.
        @{ Version = $packageVersion; URL32 = $url; Checksum32 = $hash; SoftwareVersion = $softwareVersion }
    } finally {
        if ($database) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($database) }
        if ($installer) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($installer) }
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Update-Package -ChecksumFor 'none'
