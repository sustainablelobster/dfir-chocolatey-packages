[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Package,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'other-test-catalog.json') -Raw | ConvertFrom-Json
$entry = $catalog.PSObject.Properties[$Package].Value
if (-not $entry) { throw "No runtime smoke-test configuration for $Package" }
$packageDir = Join-Path (Join-Path $env:ChocolateyInstall 'lib') $Package
$toolDir = Join-Path $packageDir 'tools'
$shim = Join-Path $env:ChocolateyInstall "bin\$($entry.exe)"
$roots = if ($entry.nativeGui) { @(Join-Path ${env:ProgramFiles(x86)} "Digital Detective"; Join-Path $env:ProgramFiles "Digital Detective") } else { @($toolDir) }
function Find-InstalledExe {
    foreach ($root in $roots) {
        if (Test-Path -LiteralPath $root) { Get-ChildItem -LiteralPath $root -Recurse -Filter $entry.exe -File }
    }
}

if ($Uninstall) {
    if (Test-Path -LiteralPath $shim) { throw "$Package shim survived uninstall" }
    if (@(Find-InstalledExe).Count -ne 0) { throw "$Package executable survived uninstall" }
    return
}

$executables = @(Find-InstalledExe)
if ($executables.Count -ne 1) { throw "Expected exactly one installed $($entry.exe), got $($executables.Count)" }
$exe = $executables[0]
if (-not $entry.nativeGui -and -not (Test-Path -LiteralPath $shim)) { throw "Missing installed shim for $($entry.exe)" }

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
        Write-Host "Detected shared framework $($framework.name) $($framework.version)"
        switch ($framework.name) {
            'Microsoft.WindowsDesktop.App' {
                if ($dependencies -notcontains "dotnet-$major.0-desktopruntime") {
                    throw "Undeclared .NET $major Desktop Runtime dependency"
                }
            }
            'Microsoft.NETCore.App' {
                if ($dependencies -notcontains "dotnet-$major.0-runtime" -and $dependencies -notcontains "dotnet-$major.0-desktopruntime") {
                    throw "Undeclared .NET $major Runtime dependency"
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

throw 'Unsupported audit configuration: expected GUI package'
