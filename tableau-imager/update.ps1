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

# Query installer properties read-only using Windows Installer's native API.
# Explicitly typed handles avoid the COM argument-marshalling ambiguity.
if (-not ('TableauMsi' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class TableauMsi {
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiOpenDatabaseW(string path, IntPtr persist, out uint database);
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiDatabaseOpenViewW(uint database, string query, out uint view);
    [DllImport("msi.dll")]
    private static extern uint MsiViewExecute(uint view, uint record);
    [DllImport("msi.dll")]
    private static extern uint MsiViewFetch(uint view, out uint record);
    [DllImport("msi.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern uint MsiRecordGetStringW(uint record, uint field, StringBuilder buffer, ref uint length);
    [DllImport("msi.dll")]
    private static extern uint MsiCloseHandle(uint handle);
    private static void Check(uint result, string action) {
        if (result != 0) throw new InvalidOperationException(action + " failed: " + result);
    }
    public static string Property(string path, string property) {
        if (property != "ProductName" && property != "ProductVersion")
            throw new ArgumentException("Unexpected installer property");
        uint database = 0, view = 0, record = 0;
        try {
            Check(MsiOpenDatabaseW(path, IntPtr.Zero, out database), "Open read-only MSI");
            string query = "SELECT `Value` FROM `Property` WHERE `Property` = '" + property + "'";
            Check(MsiDatabaseOpenViewW(database, query, out view), "Open property query");
            Check(MsiViewExecute(view, 0), "Execute property query");
            Check(MsiViewFetch(view, out record), "Fetch " + property);
            var buffer = new StringBuilder(1024);
            uint size = (uint)buffer.Capacity;
            Check(MsiRecordGetStringW(record, 1, buffer, ref size), "Read " + property);
            return buffer.ToString();
        } finally {
            if (record != 0) MsiCloseHandle(record);
            if (view != 0) MsiCloseHandle(view);
            if (database != 0) MsiCloseHandle(database);
        }
    }
}
'@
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
    try {
        # Inspect a temporary download. Never embed proprietary MSI files.
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $path
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($proposed -eq $previous -and $hash -ne $oldHash.Groups[1].Value) {
            throw 'Existing version MSI changed; review the new bytes before updating'
        }
        $name = [TableauMsi]::Property($path, 'ProductName')
        $softwareVersion = [TableauMsi]::Property($path, 'ProductVersion')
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
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

Update-Package -ChecksumFor 'none'
