$ErrorActionPreference = 'Stop'
$SoftwareVersion = '2.28.2'
$MinimumPython = '3.8.0'
. (Join-Path $PSScriptRoot 'Resolve-Python.ps1')
$python = Resolve-PackagePython ([version]$MinimumPython)
$venv = Join-Path $PSScriptRoot 'vol3_virtualenv'
# Python's built-in venv avoids introducing a newer virtualenv requirement.
& $python -m venv --clear $venv
if ($LASTEXITCODE -ne 0) { throw "Python venv creation failed ($LASTEXITCODE)" }
$venvPython = Join-Path $venv 'Scripts\python.exe'
& $venvPython -m pip install --disable-pip-version-check "volatility3==$SoftwareVersion"
if ($LASTEXITCODE -ne 0) { throw "pip install failed ($LASTEXITCODE)" }
$actual = & $venvPython -c "from importlib.metadata import version; print(version('volatility3'))"
if ($LASTEXITCODE -ne 0 -or $actual -ne $SoftwareVersion) { throw 'Installed Volatility version mismatch' }
if (-not (Test-Path -LiteralPath (Join-Path $venv 'Scripts\vol.exe'))) { throw 'Missing Volatility launcher' }
Get-ChildItem -LiteralPath $venv -File -Recurse -Filter '*.exe' | Where-Object Name -notlike 'vol*' | ForEach-Object {
    New-Item -Path ($_.FullName + '.ignore') -ItemType File -Force | Out-Null
}
