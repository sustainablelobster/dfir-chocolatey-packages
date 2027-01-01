[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Package,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'zimmerman-test-catalog.json') -Raw | ConvertFrom-Json
$entry = $catalog.PSObject.Properties[$Package].Value
if (-not $entry) { throw "No runtime smoke-test configuration for $Package" }
$packageDir = Join-Path (Join-Path $env:ChocolateyInstall 'lib') $Package
$toolDir = Join-Path $packageDir 'tools'
$shim = Join-Path $env:ChocolateyInstall "bin\$($entry.exe)"

if ($Uninstall) {
    if (Test-Path -LiteralPath $shim) { throw "$Package shim survived uninstall" }
    if (Test-Path -LiteralPath $toolDir) {
        if (Get-ChildItem -LiteralPath $toolDir -Recurse -Filter $entry.exe) {
            throw "$Package executable survived uninstall"
        }
    }
    return
}

$executables = @(Get-ChildItem -LiteralPath $toolDir -Recurse -Filter $entry.exe -File)
if ($executables.Count -ne 1) { throw "Expected exactly one installed $($entry.exe), got $($executables.Count)" }
$exe = $executables[0]
if (-not (Test-Path -LiteralPath $shim)) { throw "Missing installed shim for $($entry.exe)" }

# Hosted runners already have several runtimes installed. Verify declared package
# dependencies against the app's requested shared frameworks so preinstalled
# runtimes cannot conceal a missing dependency in package metadata.
$runtimeConfig = [IO.Path]::Combine($exe.DirectoryName, [IO.Path]::GetFileNameWithoutExtension($exe.Name) + '.runtimeconfig.json')
if (Test-Path -LiteralPath $runtimeConfig) {
    $runtime = (Get-Content -LiteralPath $runtimeConfig -Raw | ConvertFrom-Json).runtimeOptions
    $frameworks = @($runtime.framework) + @($runtime.frameworks)
    $nuspecs = @(Get-ChildItem -LiteralPath $packageDir -Filter '*.nuspec' -File)
    if ($nuspecs.Count -ne 1) { throw 'Cannot inspect installed nuspec dependencies' }
    $metadata = ([xml](Get-Content -LiteralPath $nuspecs[0].FullName -Raw)).package.metadata
    $dependencies = @($metadata.dependencies.dependency | ForEach-Object { $_.id })
    foreach ($framework in $frameworks) {
        if (-not $framework) { continue }
        $major = ([version]$framework.version).Major
        if ($major -ne 10) { throw "Unexpected shared framework version $($framework.version)" }
        switch ($framework.name) {
            'Microsoft.WindowsDesktop.App' {
                if ($dependencies -notcontains 'dotnet-10.0-desktopruntime') {
                    throw 'Undeclared .NET 10 Desktop Runtime dependency'
                }
            }
            'Microsoft.NETCore.App' {
                if ($dependencies -notcontains 'dotnet-10.0-runtime' -and $dependencies -notcontains 'dotnet-10.0-desktopruntime') {
                    throw 'Undeclared .NET 10 Runtime dependency'
                }
            }
            default { throw "Shared framework $($framework.name) needs dependency review" }
        }
    }
}

$work = Join-Path $env:RUNNER_TEMP "$Package-smoke-$PID"
New-Item -ItemType Directory -Path $work | Out-Null
if ($entry.gui) {
    # Launch the actual installed GUI binary, not merely a shim process.
    $process = Start-Process -FilePath $exe.FullName -WorkingDirectory $exe.DirectoryName -PassThru
    try {
        $deadline = (Get-Date).AddSeconds(30)
        do {
            Start-Sleep -Milliseconds 500
            $process.Refresh()
            if ($process.HasExited) { throw "GUI exited unexpectedly: $($process.ExitCode)" }
            $title = $process.MainWindowTitle
        } until (($process.MainWindowHandle -ne 0 -and $title) -or (Get-Date) -ge $deadline)
        if ($process.MainWindowHandle -eq 0 -or -not $title) { throw 'No GUI window appeared' }
        if ($title -match '(?i)\.NET.*(install|runtime)|error|exception|not found') { throw "GUI startup error: $title" }
        Start-Sleep -Seconds 2
        $process.Refresh()
        if ($process.HasExited) { throw "GUI closed during startup: $($process.ExitCode)" }
        Write-Host "GUI smoke passed: $($entry.exe) opened window '$title'"
    } finally {
        if (-not $process.HasExited) {
            $null = $process.CloseMainWindow()
            if (-not $process.WaitForExit(5000)) { Stop-Process -Id $process.Id -Force }
        }
    }
    return
}

function Invoke-Tool([string[]]$Arguments, [string]$Expected) {
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $shim
    $start.Arguments = $Arguments -join ' '
    $start.WorkingDirectory = $exe.DirectoryName
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $run = New-Object System.Diagnostics.Process
    $run.StartInfo = $start
    try {
        if (-not $run.Start()) { throw "Could not start $($entry.exe)" }
        $stdout = $run.StandardOutput.ReadToEndAsync()
        $stderr = $run.StandardError.ReadToEndAsync()
        if (-not $run.WaitForExit(30000)) {
            $run.Kill()
            throw "Tool timed out: $($entry.exe) $($Arguments -join ' ')"
        }
        $run.WaitForExit()
        $code = $run.ExitCode
        $txt = $stdout.GetAwaiter().GetResult() + [Environment]::NewLine + $stderr.GetAwaiter().GetResult()
        Write-Host $txt
        if ($code -ne 0 -or $txt -match '(?i)you must install or update .NET|framework.*not found|could not load file or assembly|unhandled exception|failed to load') {
            throw "Runtime launch failed: $($entry.exe), exit $code"
        }
        if ($txt -notmatch $Expected) { throw "Unexpected runtime output from $($entry.exe)" }
    } finally {
        $run.Dispose()
    }
}

Invoke-Tool @('--help') '(?i)usage|options|examples|show help'

# Representative functional tests with local synthetic files, beyond startup.
if ($Package -eq 'bstrings') {
    $fixture = Join-Path $work 'probe.txt'
    Set-Content -LiteralPath $fixture -Value 'DFIRPackageCISyntheticString' -Encoding ASCII
    Invoke-Tool @('-f', ('"' + $fixture + '"')) 'DFIRPackageCISyntheticString'
}
if ($Package -eq 'lecmd') {
    $fixture = Join-Path $work 'probe.lnk'
    $wsh = New-Object -ComObject WScript.Shell
    $link = $wsh.CreateShortcut($fixture)
    $link.TargetPath = Join-Path $env:WINDIR 'notepad.exe'
    $link.Save()
    Invoke-Tool @('-f', ('"' + $fixture + '"'), '--csv', ('"' + $work + '"'), '--csvf', 'probe.csv') '(?i)processed|notepad|csv'
    $csv = Join-Path $work 'probe.csv'
    if (-not (Test-Path -LiteralPath $csv) -or (Get-Content -LiteralPath $csv -Raw) -notmatch '(?i)notepad\.exe') {
        throw 'LECmd did not parse the synthetic shortcut'
    }
}

if ($Package -eq 'evtxecmd') { & (Join-Path $PSScriptRoot 'Smoke-EvtxECmd.ps1') -Package $Package }

Write-Host "CLI runtime smoke passed: $($entry.exe)"
