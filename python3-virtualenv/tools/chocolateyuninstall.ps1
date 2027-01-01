$ErrorActionPreference = 'Stop'
$record = Join-Path $PSScriptRoot 'installed-python.txt'
if (-not (Test-Path -LiteralPath $record)) { throw 'Cannot identify the interpreter used by this package' }
$python = (Get-Content -LiteralPath $record -Raw).Trim()
if (-not (Test-Path -LiteralPath $python -PathType Leaf)) { throw 'The recorded Python interpreter is no longer available' }
& $python -m pip uninstall --yes virtualenv
if ($LASTEXITCODE -ne 0) { throw "pip uninstall failed ($LASTEXITCODE)" }
& $python -c "import importlib.util, sys; sys.exit(1 if importlib.util.find_spec('virtualenv') else 0)"
if ($LASTEXITCODE -ne 0) { throw 'virtualenv still importable after removal' }
Remove-Item -LiteralPath $record -Force
