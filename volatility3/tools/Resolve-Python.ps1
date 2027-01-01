function Resolve-PackagePython([version]$MinimumVersion) {
    # PEP 514 registry entries identify real Python installations, including the
    # Python dependency installed or reused by Chocolatey. Ignore Store aliases.
    $paths = @()
    foreach ($root in 'HKLM:\SOFTWARE\Python\PythonCore','HKCU:\SOFTWARE\Python\PythonCore','HKLM:\SOFTWARE\WOW6432Node\Python\PythonCore') {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($key in Get-ChildItem -LiteralPath $root) {
            $installPath = Join-Path $key.PSPath 'InstallPath'
            if (-not (Test-Path -LiteralPath $installPath)) { continue }
            $reg = Get-Item -LiteralPath $installPath
            $exe = $reg.GetValue('ExecutablePath')
            if (-not $exe -and $reg.GetValue('')) { $exe = Join-Path ($reg.GetValue('')) 'python.exe' }
            if ($exe) { $paths += $exe }
        }
    }
    $paths += @(Get-Command python.exe -All -ErrorAction SilentlyContinue | ForEach-Object Source)
    $available = foreach ($path in ($paths | Select-Object -Unique)) {
        if (-not $path -or $path -match '(?i)WindowsApps' -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try {
            $ver = & $path -c 'import platform; print(platform.python_version())' 2>$null
            if ($LASTEXITCODE -ne 0) { continue }
            $v = [version]$ver
            if ($v.Major -eq 3 -and $v -ge $MinimumVersion) {
                [pscustomobject]@{ Path = $path; Version = $v }
            }
        } catch { continue }
    }
    $selected = $available | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $selected) { throw "A real Python $MinimumVersion or later interpreter is required" }
    Write-Host "Using Python $($selected.Version) at $($selected.Path)"
    return $selected.Path
}
