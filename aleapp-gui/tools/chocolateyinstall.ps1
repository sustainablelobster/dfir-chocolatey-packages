$ErrorActionPreference = 'Stop'

$ToolsDir = "$(Split-Path -parent $MyInvocation.MyCommand.Definition)"
$ZipPath = (Get-ChildItem -Path $ToolsDir -Filter 'aleappGUI_Windows.zip').FullName
Get-ChocolateyUnzip -FileFullPath64 $ZipPath -Destination $ToolsDir
Remove-Item -Path $ZipPath -Force

# Upstream combines command-line and GUI modes in one executable.
# Preserve the historical GUI package command without colliding with the CLI package.
$exe = Join-Path $ToolsDir 'aleapp.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Expected combined upstream executable is missing' }
Rename-Item -LiteralPath $exe -NewName 'aleappGUI.exe'
