[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Package,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'leapp-test-catalog.json') -Raw | ConvertFrom-Json
$entry = $catalog.PSObject.Properties[$Package].Value
if (-not $entry) { throw "No LEAPP runtime test for $Package" }
$packageDir = Join-Path $env:ChocolateyInstall "lib\$Package"
$toolDir = Join-Path $packageDir 'tools'
$shim = Join-Path $env:ChocolateyInstall "bin\$($entry.exe)"
if ($Uninstall) {
    if (Test-Path -LiteralPath $shim) { throw "$Package shim survived uninstall" }
    if ((Test-Path -LiteralPath $toolDir) -and (Get-ChildItem -LiteralPath $toolDir -Recurse -Filter $entry.exe)) {
        throw "$Package executable survived uninstall"
    }
    return
}
$files = @(Get-ChildItem -LiteralPath $toolDir -File -Recurse -Filter $entry.exe)
if ($files.Count -ne 1 -or -not (Test-Path -LiteralPath $shim)) { throw 'Expected executable or shim is missing' }
$exe = $files[0]
$signature = Get-AuthenticodeSignature -LiteralPath $exe.FullName
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Alexis Brignoni') {
    throw "Upstream Windows signature not verified: $($signature.Status)"
}
if (-not (Test-Path -LiteralPath (Join-Path $toolDir 'LICENSES'))) {
    throw 'Bundled third-party license notices are missing'
}
$work = Join-Path $env:RUNNER_TEMP "$Package-smoke-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $work | Out-Null

# The unified portable build has a real CLI and GUI. Exercise both; the GUI
# packages keep their historical alias for users who install both variants.
if (-not $entry.legacyGui) {
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $shim
    $start.Arguments = '--help'
    $start.WorkingDirectory = $exe.DirectoryName
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $run = New-Object System.Diagnostics.Process
    $run.StartInfo = $start
    try {
        if (-not $run.Start()) { throw 'Could not launch the CLI' }
        $stdout = $run.StandardOutput.ReadToEndAsync()
        $stderr = $run.StandardError.ReadToEndAsync()
        if (-not $run.WaitForExit(90000)) {
            $run.Kill()
            throw 'Command-line launch timed out'
        }
        $run.WaitForExit()
        $code = $run.ExitCode
        $out = $stdout.GetAwaiter().GetResult() + [Environment]::NewLine + $stderr.GetAwaiter().GetResult()
        Write-Host $out
        if ($code -ne 0 -or $out -notmatch '(?i)usage|options|optional arguments' -or $out -match '(?i)traceback|modulenotfounderror|failed to execute script') {
            throw "CLI failed: $code"
        }
    } finally {
        $run.Dispose()
    }
}
# PyInstaller may launch a child process with the same executable name. Check
# that a newly launched process displays a real LEAPP window, not just a PID.
$name = [IO.Path]::GetFileNameWithoutExtension($exe.Name)
$baseline = @(Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object Id)
$launched = Start-Process -FilePath $exe.FullName -WorkingDirectory $exe.DirectoryName -PassThru
try {
    $deadline = (Get-Date).AddSeconds(90)
    do {
        Start-Sleep -Seconds 1
        $children = @(Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $baseline -notcontains $_.Id })
        $window = @($children | Where-Object {
            $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -match '(?i)aleapp|ileapp|android|ios'
        })
        if ($launched.HasExited -and $children.Count -eq 0) { throw "GUI failed to start: $($launched.ExitCode)" }
    } until ($window.Count -gt 0 -or (Get-Date) -ge $deadline)
    if ($window.Count -eq 0) { throw 'LEAPP did not display its GUI' }
    if ($window[0].MainWindowTitle -match '(?i)error|exception|failed') { throw 'LEAPP displayed a startup error' }
    Write-Host "GUI runtime smoke passed: $($window[0].MainWindowTitle)"
} finally {
    Get-Process -Name $name -ErrorAction SilentlyContinue |
        Where-Object { $baseline -notcontains $_.Id } |
        Stop-Process -Force -ErrorAction SilentlyContinue
}
