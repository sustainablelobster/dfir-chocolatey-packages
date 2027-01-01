$ErrorActionPreference = 'Stop'
$SoftwareVersion = '21.19.0'
$MinimumPython = '3.10'
. (Join-Path $PSScriptRoot 'Resolve-Python.ps1')
$python = Resolve-PackagePython ([version]$MinimumPython)
& $python -m pip install --disable-pip-version-check "virtualenv==$SoftwareVersion"
if ($LASTEXITCODE -ne 0) { throw "pip install failed ($LASTEXITCODE)" }
$actual = & $python -c "from importlib.metadata import version; print(version('virtualenv'))"
if ($LASTEXITCODE -ne 0 -or $actual -ne $SoftwareVersion) { throw 'Installed virtualenv version mismatch' }
Set-Content -LiteralPath (Join-Path $PSScriptRoot 'installed-python.txt') -Value $python -Encoding UTF8
