[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9.-]*$')][string]$Package,
    [Parameter(Mandatory)][ValidatePattern('^[0-9.]+$')][string]$Version
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$catalog = Get-Content (Join-Path $PSScriptRoot 'published-catalog.json') -Raw | ConvertFrom-Json
$entry = @($catalog | Where-Object { $_.package -eq $Package })
if ($entry.Count -ne 1 -or $entry[0].version -ne $Version) { throw 'Unexpected audit package/version' }
$entry = $entry[0]
$work = Join-Path $env:RUNNER_TEMP "audit-$Package"
New-Item -Path $work -ItemType Directory -Force | Out-Null
$community = 'https://community.chocolatey.org/api/v2/'
$pkgDir = Join-Path $env:ChocolateyInstall "lib\$Package"
$toolsDir = Join-Path $pkgDir 'tools'
$choco = Join-Path $env:ChocolateyInstall 'bin\choco.exe'
$binDir = Join-Path $env:ChocolateyInstall 'bin'
function Invoke-Checked([string]$File,[string]$Arguments,[int]$Timeout=60,[string]$Directory=$work,[int[]]$Codes=@(0),[switch]$Quiet) {
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $File
    $start.Arguments = $Arguments
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $run = New-Object Diagnostics.Process
    $run.StartInfo = $start
    try {
        if (-not $run.Start()) { throw "Could not start $File" }
        $out = $run.StandardOutput.ReadToEndAsync()
        $err = $run.StandardError.ReadToEndAsync()
        if (-not $run.WaitForExit($Timeout * 1000)) {
            & taskkill.exe /PID $run.Id /T /F | Out-Null
            throw "Timed out after ${Timeout}s: $File $Arguments"
        }
        $run.WaitForExit()
        $result = $out.GetAwaiter().GetResult() + "`n" + $err.GetAwaiter().GetResult()
        if ($Quiet) { Write-Host "Captured $($result.Length) characters from $File" } else { Write-Host $result }
        if ($run.ExitCode -notin $Codes) { throw "$File exited $($run.ExitCode)" }
        if (-not $Quiet -and $result -match '(?i)you must install or update .NET|framework.*not found|could not load file or assembly|unhandled exception|ModuleNotFoundError|ImportError:|failed to load') { throw 'Runtime dependency error' }
        return $result
    } finally { $run.Dispose() }
}
function Get-InstalledVersion([string]$Id=$Package) {
    $out = & $choco list $Id --exact --limit-output
    if ($LASTEXITCODE -ne 0) { throw 'Chocolatey list failed' }
    $record = @($out | Where-Object { $_ -match "^$([regex]::Escape($Id))\|" })
    if ($record.Count -gt 1) { throw "Multiple versions of $Id installed" }
    if ($record.Count -eq 1) { return ($record[0] -split '\|',2)[1] }
}
function Refresh-AuditPath {
    $paths = @([Environment]::GetEnvironmentVariable('Path','Machine') -split ';') + @([Environment]::GetEnvironmentVariable('Path','User') -split ';')
    # Hosted-toolcache Python must not satisfy package requirements.
    $env:Path = (@($binDir) + @($paths | Where-Object { $_ -and $_ -notmatch '(?i)hostedtoolcache|Miniconda|Anaconda' } | Select-Object -Unique)) -join ';'
}
function Find-Executable([string[]]$Names,[string[]]$Roots) {
    foreach ($name in $Names) {
        foreach ($root in $Roots) {
            if ($root -and (Test-Path -LiteralPath $root)) {
                $matches = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter $name -ErrorAction SilentlyContinue)
                if ($matches.Count -gt 0) { return $matches[0] }
            }
        }
    }
    throw "Installed executable not found: $($Names -join ', ')"
}
function Get-NativeRoots {
    @($toolsDir,$env:ProgramFiles,${env:ProgramFiles(x86)})
}
function Assert-Gui($Exe) {
    $p = Start-Process -FilePath $Exe.FullName -WorkingDirectory $Exe.DirectoryName -PassThru
    try {
        $limit = (Get-Date).AddSeconds(60)
        do {
            Start-Sleep -Milliseconds 500
            $p.Refresh()
            if ($p.HasExited) { throw "GUI exited during start: $($p.ExitCode)" }
            $title = $p.MainWindowTitle
        } until (($p.MainWindowHandle -ne 0 -and $title) -or (Get-Date) -ge $limit)
        if ($p.MainWindowHandle -eq 0 -or -not $title) { throw "No visible window: $($Exe.Name)" }
        if ($title -match '(?i)\.NET.*(install|runtime)|error|exception|not found') { throw "Startup error: $title" }
        Start-Sleep -Seconds 3
        $p.Refresh()
        if ($p.HasExited) { throw "GUI closed during startup: $($p.ExitCode)" }
        Write-Host "GUI visible: $($Exe.Name): $title"
    } finally {
        if (-not $p.HasExited) {
            $null = $p.CloseMainWindow()
            if (-not $p.WaitForExit(5000)) { & taskkill.exe /PID $p.Id /T /F | Out-Null }
        }
    }
}
function Assert-DeclaredRuntime($Exe) {
    $path = Join-Path $Exe.DirectoryName ($Exe.BaseName + '.runtimeconfig.json')
    if (-not (Test-Path -LiteralPath $path)) { return }
    $runtime = (Get-Content $path -Raw | ConvertFrom-Json).runtimeOptions
    $meta = ([xml](Get-Content (Join-Path $pkgDir "$Package.nuspec") -Raw)).package.metadata
    $deps = @($meta.dependencies.dependency | ForEach-Object id)
    foreach ($f in (@($runtime.framework) + @($runtime.frameworks))) {
        if (-not $f) { continue }
        $m = ([version]$f.version).Major
        switch ($f.name) {
            'Microsoft.WindowsDesktop.App' { if ($deps -notcontains "dotnet-$m.0-desktopruntime") { throw "Undeclared .NET $m Desktop runtime" } }
            'Microsoft.NETCore.App' { if ($deps -notcontains "dotnet-$m.0-runtime" -and $deps -notcontains "dotnet-$m.0-desktopruntime") { throw "Undeclared .NET $m runtime" } }
            default { throw "Review shared framework $($f.name) version $($f.version)" }
        }
    }
}
function Get-Python {
    # Chocolatey's Python installer can reuse an identical hosted-runner Python;
    # verify the registered dependency and its exact interpreter, not the Store alias.
    $version = Get-InstalledVersion 'python3'
    if (-not $version) { $version = Get-InstalledVersion 'python' }
    if (-not $version) { throw 'Chocolatey Python dependency not installed' }
    $v = [version]$version
    $tag = "$($v.Major).$($v.Minor)"
    $keys = @("HKLM:\SOFTWARE\Python\PythonCore\$tag\InstallPath",
              "HKCU:\SOFTWARE\Python\PythonCore\$tag\InstallPath",
              "HKLM:\SOFTWARE\WOW6432Node\Python\PythonCore\$tag\InstallPath")
    foreach ($key in $keys) {
        if (-not (Test-Path $key)) { continue }
        $reg = Get-Item -LiteralPath $key
        $candidate = $reg.GetValue('ExecutablePath')
        if (-not $candidate -and $reg.GetValue('')) { $candidate = Join-Path ($reg.GetValue('')) 'python.exe' }
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        $actual = & $candidate -c 'import platform; print(platform.python_version())'
        if ($LASTEXITCODE -ne 0 -or [version]$actual -ne $v) { continue }
        Write-Host "Chocolatey Python $version registered interpreter: $candidate"
        return $candidate
    }
    throw "Registered Chocolatey Python $version has no working interpreter"
}
function Assert-PythonRequirement($Python,[string]$Distribution) {
    $r = & $Python -c "from importlib.metadata import metadata; print(metadata('$Distribution')['Requires-Python'])"
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read upstream Python dependency metadata' }
    $meta = ([xml](Get-Content (Join-Path $pkgDir "$Package.nuspec") -Raw)).package.metadata
    $d = @($meta.dependencies.dependency | Where-Object id -eq 'python3')
    if ($r -notmatch '^>=(\d+\.\d+(?:\.\d+)?)$' -or $d.Count -ne 1) { throw "Review Python requirement $r / nuspec $($d.version)" }
    if ([version]$d[0].version -lt [version]$Matches[1]) {
        throw "Package declares Python $($d[0].version) but $Distribution requires $r"
    }
}

if (Get-InstalledVersion) { throw 'Target already installed; not a clean baseline' }
Refresh-AuditPath
$preexisting = @()
foreach ($name in $entry.executables) {
    $p = Join-Path $binDir $name
    if (Test-Path -LiteralPath $p) { $preexisting += $p }
}
if ($preexisting.Count) { throw "Target shims already exist: $preexisting" }
# Use the exact public nupkg, then compare bytes to Chocolatey's installed archive.
$nupkg = Join-Path $work "$Package.$Version.nupkg"
Invoke-WebRequest -UseBasicParsing -Uri "$($community)package/$Package/$Version" -OutFile $nupkg
$hash = (Get-FileHash $nupkg -Algorithm SHA256).Hash
Write-Host "Public package $Package $Version SHA256 $hash"
$null = Invoke-Checked $choco "install $Package --version=$Version --source=`"$work;$community`" --yes --no-progress" 1050 $work @(0,1641,3010)
if ((Get-InstalledVersion) -ne $Version) { throw "Installed version differs from $Version" }
$installed = Join-Path $pkgDir "$Package.nupkg"
if (-not (Test-Path -LiteralPath $installed) -or (Get-FileHash $installed -Algorithm SHA256).Hash -ne $hash) { throw 'Installed archive does not match public nupkg' }
Write-Host "INSTALL PASS: $Package $Version exact public archive"
Refresh-AuditPath
$exe = $null
$shims = @()
$runtimeError = $null
try {
    if ($entry.executables.Count -gt 0) {
        $roots = if ($entry.kind -in 'native-gui','bulk') { Get-NativeRoots } else { @($toolsDir) }
        $exe = Find-Executable $entry.executables $roots
        Write-Host "Executable: $($exe.FullName)"
        Assert-DeclaredRuntime $exe
        if ($entry.kind -notin 'native-gui','bulk') {
            $shimPath = Join-Path $binDir $exe.Name
            if (-not (Test-Path -LiteralPath $shimPath)) { throw "Missing shim $($exe.Name)" }
            $shims += $shimPath
        }
    }
    switch ($entry.kind) {
        'gui' {
            if ($Package -eq 'autorunner') {
                $sig = Join-Path $toolsDir 'Tools\sigcheck.exe'
                if (-not (Test-Path -LiteralPath $sig)) { throw 'Required sigcheck executable link is missing' }
                $null = Invoke-Checked $sig '-accepteula -?' 30 $toolsDir @(0,1,-1)
            }
            Assert-Gui $exe
        }
        'native-gui' { Assert-Gui $exe }
        'cli' {
            $out = Invoke-Checked $shimPath '--help' 90 $exe.DirectoryName @(0,1,2)
            if ($out -notmatch '(?i)usage|options|help|flags|version') { throw 'No recognizable CLI help' }
        }
        'bulk' {
            $fixture = Join-Path $work 'probe.txt'
            Set-Content $fixture 'synthetic-data audit-test@example.com' -Encoding ASCII
            $outDir = Join-Path $work 'output'
            $null = Invoke-Checked $exe.FullName "-o `"$outDir`" `"$fixture`"" 120 $exe.DirectoryName
            $email = Join-Path $outDir 'email.txt'
            if (-not (Test-Path $email) -or (Get-Content $email -Raw) -notmatch 'audit-test@example\.com') { throw 'Synthetic email extraction failed' }
        }
        'web' {
            $html = @(Get-ChildItem $toolsDir -File -Recurse -Filter 'CyberChef*.html')
            if ($html.Count -ne 1) { throw "Expected one installed HTML application, got $($html.Count)" }
            $shortcut = Join-Path $env:USERPROFILE 'Desktop\CyberChef.lnk'
            if (-not (Test-Path $shortcut)) { throw 'Desktop shortcut missing' }
            $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
            if ($link.TargetPath -ne $html[0].FullName) { throw 'Desktop shortcut has wrong target' }
            $edge = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'
            if (-not (Test-Path $edge)) { throw 'Browser test prerequisite missing on runner' }
            $uri = ([uri]$html[0].FullName).AbsoluteUri
            $dom = Invoke-Checked $edge "--headless --disable-gpu --no-first-run --user-data-dir=`"$work\edge`" --virtual-time-budget=15000 --dump-dom `"$uri`"" 90 $work -Quiet
            if ($dom -notmatch '(?i)<title>CyberChef' -or $dom -notmatch '(?i)id="(?:input-text|output-text|recipe)' ) { throw 'CyberChef app failed to render' }
        }
        'hindsight-web' {
            $p = Start-Process $exe.FullName -WorkingDirectory $exe.DirectoryName -PassThru
            try {
                $limit = (Get-Date).AddSeconds(90)
                $ok = $false
                do {
                    Start-Sleep -Seconds 2
                    $p.Refresh()
                    if ($p.HasExited) { throw "Hindsight GUI exited $($p.ExitCode)" }
                    try { $response = Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:8080/' -TimeoutSec 3; $ok = $response.StatusCode -eq 200 -and $response.Content -match '(?i)hindsight' } catch {}
                } until ($ok -or (Get-Date) -ge $limit)
                if (-not $ok) { throw 'Local Hindsight web application did not respond' }
                Write-Host 'Hindsight local application responded HTTP 200'
            } finally { if (-not $p.HasExited) { & taskkill.exe /PID $p.Id /T /F | Out-Null } }
        }
        'venv' {
            $py = Get-Python
            $v = Invoke-Checked $py '-m virtualenv --version'
            if ($v -notmatch [regex]::Escape($Version)) { throw 'Virtualenv version mismatch' }
            $venv = Join-Path $work 'probe-venv'
            $null = Invoke-Checked $py "-m virtualenv `"$venv`"" 180
            $vpy = Join-Path $venv 'Scripts\python.exe'
            $probe = Invoke-Checked $vpy '-c "import sys; assert sys.prefix != sys.base_prefix; print(12345)"'
            if ($probe -notmatch '12345') { throw 'Real virtualenv interpreter failed' }
            Write-Host 'Virtualenv actually created and executed a Python environment'
            Assert-PythonRequirement $py 'virtualenv'
        }
        'vol' {
            $null = Get-Python
            $out = Invoke-Checked $shimPath '--help' 120 $exe.DirectoryName
            if ($out -notmatch '(?i)volatility|framework' -or $out -notmatch '(?i)windows\.info') { throw 'Volatility plugin discovery failed' }
            $vpy = Join-Path $toolsDir 'vol3_virtualenv\Scripts\python.exe'
            $out = Invoke-Checked $vpy '-c "from importlib.metadata import version; from volatility3.framework import contexts; print(version(''volatility3'')); contexts.Context()"' 60
            if ($out -notmatch [regex]::Escape($Version)) { throw 'Volatility version mismatch' }
            Write-Host 'Volatility CLI and framework context executed successfully'
            Assert-PythonRequirement $vpy 'volatility3'
        }
        'meta' {
            $meta = ([xml](Get-Content (Join-Path $pkgDir "$Package.nuspec") -Raw)).package.metadata
            $deps = @($meta.dependencies.dependency)
            if ($deps.Count -eq 0) { throw 'Meta-package contains no declared dependencies' }
            foreach ($dep in $deps) {
                $depVersion = Get-InstalledVersion $dep.id
                if (-not $depVersion) { throw "Meta-package dependency absent: $($dep.id)" }
                Write-Host "Dependency installed: $($dep.id) $depVersion (requires $($dep.version))"
                if ($dep.id -eq 'sbecmd') {
                    if ([version]$depVersion -lt [version]'2027.1.1') {
                        throw "Meta-package selected obsolete SBECmd $depVersion; expected approved 2027.1.1 or newer"
                    }
                    # Validate the actual dependency archive against the approved public feed.
                    $sbArchive = Join-Path $env:ChocolateyInstall 'lib\sbecmd\sbecmd.nupkg'
                    $sbPublic = Join-Path $work "sbecmd.$depVersion.nupkg"
                    Invoke-WebRequest -UseBasicParsing -Uri "$($community)package/sbecmd/$depVersion" -OutFile $sbPublic
                    $sbHash = (Get-FileHash -LiteralPath $sbPublic -Algorithm SHA256).Hash
                    if (-not (Test-Path -LiteralPath $sbArchive) -or (Get-FileHash -LiteralPath $sbArchive -Algorithm SHA256).Hash -ne $sbHash) {
                        throw 'Installed SBECmd archive differs from public feed'
                    }
                    Write-Host "SBECmd replacement $depVersion verified against exact public archive SHA256 $sbHash"
                }
            }
            if ($deps.id -notcontains 'sbecmd') { throw 'SBECmd dependency missing from meta-package' }
            Write-Host "All $($deps.Count) declared dependencies installed"
            # Actual tools, not only meta-package registration.
            foreach ($tool in 'AmcacheParser.exe','LECmd.exe','EvtxECmd.exe','SBECmd.exe') {
                $s = Join-Path $binDir $tool
                if (-not (Test-Path -LiteralPath $s)) { throw "Missing dependency shim $tool" }
                $out = Invoke-Checked $s '--help' 60
                if ($out -notmatch '(?i)usage|options|help') { throw "Dependency $tool did not execute" }
                Write-Host "Dependency runtime PASS: $tool"
            }
        }
        default { throw "Unsupported audit kind $($entry.kind)" }
    }
    Write-Host "RUNTIME PASS: $Package"
} catch {
    $runtimeError = $_
    Write-Host "RUNTIME FAIL: $Package : $($_.Exception.Message)"
}
# Uninstall even when runtime failed, report independently.
$uninstallError = $null
try {
    $null = Invoke-Checked $choco "uninstall $Package --yes --no-progress" 300
    if (Get-InstalledVersion) { throw 'Package still registered after uninstall' }
    foreach ($s in $shims) { if (Test-Path -LiteralPath $s) { throw "Shim survived uninstall: $s" } }
    if ($exe -and (Test-Path -LiteralPath $exe.FullName)) { throw "Installed executable survived uninstall: $($exe.FullName)" }
    if ($entry.kind -eq 'web' -and (Test-Path (Join-Path $env:USERPROFILE 'Desktop\CyberChef.lnk'))) { throw 'CyberChef shortcut survived' }
    if ($entry.kind -eq 'venv') {
        $py = Get-Python
        & $py -c 'import importlib.util; import sys; sys.exit(1 if importlib.util.find_spec("virtualenv") else 0)'
        if ($LASTEXITCODE -ne 0) { throw 'virtualenv module survived uninstall' }
    }
    Write-Host "UNINSTALL PASS: $Package"
} catch { $uninstallError = $_; Write-Host "UNINSTALL FAIL: $Package : $($_.Exception.Message)" }
if ($runtimeError) { throw $runtimeError }
if ($uninstallError) { throw $uninstallError }
Write-Host "AUDIT PASS: $Package $Version"
