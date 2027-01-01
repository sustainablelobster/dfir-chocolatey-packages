$ErrorActionPreference = 'Stop'
$SoftwareVersion = '5.7.26188.46'
$DownloadUrl = 'https://www.digital-detective.net/download/download.php?downcode=ae2znu5994j1lforlh03'
$Sha256 = 'BE3383C8C37AF8A8E2978011009D8BB3041C294EEDA0EC8424341C8CEC2E064F'
if ($Sha256 -notmatch '^[0-9a-fA-F]{64}$') { throw 'Package is missing its verified download checksum' }
if ($DownloadUrl -notmatch '^https://www\.digital-detective\.net/download/download\.php\?downcode=[a-zA-Z0-9]+$') { throw 'Unexpected vendor download URL' }

$TempDir = Join-Path $env:TEMP ('DCode-' + [guid]::NewGuid().ToString())
New-Item -Path $TempDir -ItemType Directory | Out-Null
$ZipFile = Join-Path $TempDir "DCode-x86-EN-$SoftwareVersion.zip"
$Installer = Join-Path $TempDir "DCode-x86-EN-$SoftwareVersion.exe"
try {
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -UseBasicParsing -Uri $DownloadUrl -OutFile $ZipFile -UserAgent 'Mozilla/5.0'
    # Do not allow extraction or installer execution unless actual SHA-256 matches.
    $actual = (Get-FileHash -LiteralPath $ZipFile -Algorithm SHA256).Hash
    if ($actual -ne $Sha256) { throw "DCode ZIP SHA256 mismatch: expected $Sha256, actual $actual" }
    Get-ChocolateyUnzip -FileFullPath $ZipFile -Destination $TempDir
    if (-not (Test-Path -LiteralPath $Installer -PathType Leaf)) { throw "Expected installer not found: $Installer" }
    $packageArgs = @{
        PackageName = $env:ChocolateyPackageName
        FileType = 'EXE'
        File = $Installer
        SoftwareName = 'Digital Detective DCode*'
        SilentArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-'
        ValidExitCodes = @(0)
    }
    Install-ChocolateyInstallPackage @packageArgs
} finally { Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue }
