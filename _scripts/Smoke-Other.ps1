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
if ($entry.kind -in 'virtualenv','volatility') {
    $shim = Join-Path $env:ChocolateyInstall 'bin\vol.exe'
    if ($Uninstall) {
        if ($entry.kind -eq 'volatility') {
            if (Test-Path $shim) { throw 'Volatility shim survived uninstall' }
            if (Test-Path $toolDir) { if (Get-ChildItem $toolDir -Recurse -Filter 'vol.exe') { throw 'Volatility executable survived uninstall' } }
        } else {
            $python = $env:DFIR_TEST_VIRTUALENV_PYTHON
            if (-not $python) { throw 'Missing exact Python from runtime test' }
            & $python -c "import importlib.util, sys; sys.exit(1 if importlib.util.find_spec('virtualenv') else 0)"
            if ($LASTEXITCODE -ne 0) { throw 'virtualenv still importable after uninstall' }
        }
        return
    }
    $install = Get-Content (Join-Path $toolDir 'chocolateyinstall.ps1') -Raw
    if ($install -notmatch "(?m)^\x24SoftwareVersion\s*=\s*'([\d.]+)'") { throw 'Cannot identify packaged upstream Python distribution version' }
    $version = $Matches[1]
    if ($entry.kind -eq 'virtualenv') {
        $distribution = 'virtualenv'
        $python = (Get-Content (Join-Path $toolDir 'installed-python.txt') -Raw).Trim()
        $env:DFIR_TEST_VIRTUALENV_PYTHON = $python
        $venv = Join-Path $env:RUNNER_TEMP "virtualenv-smoke-$PID"
        & $python -m virtualenv $venv
        if ($LASTEXITCODE -ne 0) { throw 'Actual virtualenv failed to create environment' }
        & (Join-Path $venv 'Scripts\python.exe') -c 'import sys; assert sys.prefix != sys.base_prefix; print(12345)'
        if ($LASTEXITCODE -ne 0) { throw 'Created environment failed to execute Python' }
    } else {
        $distribution = 'volatility3'
        $python = Join-Path $toolDir 'vol3_virtualenv\Scripts\python.exe'
        if (-not (Test-Path $shim)) { throw 'Volatility shim missing' }
        $help = & $shim --help 2>&1 | Out-String
        Write-Host $help
        if ($LASTEXITCODE -ne 0 -or $help -notmatch '(?i)windows\.info') { throw 'Volatility runtime plugin discovery failed' }
        & $python -c 'from volatility3.framework import contexts; contexts.Context(); print(12345)'
        if ($LASTEXITCODE -ne 0) { throw 'Volatility framework failed to initialize' }
    }
    $actual = & $python -c "from importlib.metadata import version; print(version('$distribution'))"
    if ($LASTEXITCODE -ne 0 -or $actual -ne $version) { throw 'Installed distribution version mismatch' }
    $requires = & $python -c "from importlib.metadata import metadata; print(metadata('$distribution')['Requires-Python'])"
    if ($LASTEXITCODE -ne 0 -or $requires -notmatch '^>=(\d+\.\d+(?:\.\d+)?)$') { throw 'Cannot verify minimum Python requirement' }
    $required = [version]$Matches[1]
    $meta = ([xml](Get-Content (Join-Path $packageDir "$Package.nuspec") -Raw)).package.metadata
    $dep = @($meta.dependencies.dependency | Where-Object id -eq 'python3')
    if ($dep.Count -ne 1 -or [version]$dep[0].version -lt $required) { throw "Undeclared Python requirement $requires" }
    Write-Host "Python runtime smoke passed: $distribution $actual, requires $requires"
    return
}

if ($entry.kind -eq 'browser') {
    $link = Join-Path $env:USERPROFILE 'Desktop\CyberChef.lnk'
    if ($Uninstall) {
        if (Test-Path $link) { throw 'CyberChef shortcut survived uninstall' }
        return
    }
    $target = (New-Object -ComObject WScript.Shell).CreateShortcut($link).TargetPath
    if (-not $target -or $target -notlike "$toolDir\CyberChef*.html") { throw 'Invalid CyberChef shortcut' }
    $chrome = Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'
    $url = ([uri]$target).AbsoluteUri + '#recipe=To_Base64()&input=YWJj'
    $dom = & $chrome --headless --disable-gpu --virtual-time-budget=15000 --dump-dom $url | Out-String
    if ($LASTEXITCODE -or $dom -notmatch 'id="recipe"' -or $dom -notmatch 'id="output"') {
        throw 'CyberChef did not initialize'
    }
    return
}
if ($entry.kind -eq 'meta') {
    if (-not $Uninstall) {
        $metadata = ([xml](Get-Content "$packageDir/$Package.nuspec" -Raw)).package.metadata
        foreach ($dep in $metadata.dependencies.dependency) {
            if (-not (Test-Path "$env:ChocolateyInstall/lib/$($dep.id)/$($dep.id).nuspec")) {
                throw "Missing dependency $($dep.id)"
            }
        }
        & "$PSScriptRoot/Smoke-Zimmerman.ps1" -Package bstrings
    }
    return
}
if ($entry.kind -eq 'native') {
    $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | ForEach-Object {
        Get-ChildItem $_ -Directory -Filter $entry.folder
    }
    $files = @($roots | ForEach-Object { Get-ChildItem $_.FullName -File -Recurse -Filter $entry.exe })
    if ($Uninstall) {
        if ($files.Count) { throw 'Native executable survived uninstall' }
        return
    }
    if ($files.Count -ne 1) { throw 'Cannot locate installed native executable' }
    $exe = $files[0]
} else {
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

}
if ($entry.kind -eq 'server') {
    $process = Start-Process $exe.FullName -WorkingDirectory $exe.DirectoryName -PassThru
    try {
        for ($i = 0; $i -lt 45; $i++) {
            if ($process.HasExited) { throw 'Hindsight server exited early' }
            try {
                $response = Invoke-WebRequest -UseBasicParsing http://localhost:8080/ -TimeoutSec 2
                if ($response.Content -match 'Hindsight') { return }
            } catch { Write-Verbose 'Waiting for server startup' }
            Start-Sleep -Seconds 1
        }
        throw 'Hindsight web UI did not start'
    } finally {
        if (-not $process.HasExited) { taskkill.exe /PID $process.Id /T /F | Out-Null }
    }
}
if ($entry.kind -eq 'help' -or $Package -eq 'bulk-extractor') {
    $stdout = Join-Path $env:RUNNER_TEMP "help-$PID.out"
    $stderr = Join-Path $env:RUNNER_TEMP "help-$PID.err"
    $process = Start-Process $exe.FullName -WorkingDirectory $exe.DirectoryName -ArgumentList '-h' -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    if (-not $process.WaitForExit(60000)) {
        $process.Kill()
        throw 'Help timed out'
    }
    $process.WaitForExit()
    $help = Get-Content $stdout,$stderr | Out-String
    if ($process.ExitCode -ne 0 -or $help -notmatch 'usage|options|arguments|flags') {
        throw "Unexpected help response from $Package (exit $($process.ExitCode))"
    }
    return
}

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
