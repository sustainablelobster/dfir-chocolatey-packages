
$ErrorActionPreference = 'Stop' # stop on all errors

$ToolsDir = "$(Split-Path -parent $MyInvocation.MyCommand.Definition)"
$MegaUrl = 'https://mega.nz/file/O8pVAIRQ#iTbG8-GkSopN0aUAflntO4Va0OLJhmKp8TcTrS-QutI'
$Sha256 = '07D4C9A1BA81429A1D37FB6D9F304ABDC382D6B236AF114937B798F330DEFF61'
$ZipPath = '.\HibernationRecon.zip'

megatools.exe dl --path="$ZipPath" $MegaUrl
Get-ChecksumValid -File $ZipPath -Checksum $Sha256 -ChecksumType 'sha256'
Get-ChocolateyUnzip -FileFullPath $ZipPath -Destination $ToolsDir
Remove-Item -Path $ZipPath -Force
$GuiPath = (Get-ChildItem -Path $ToolsDir -Filter 'HibernationRecon.exe' -Recurse).FullName
New-Item -Path ($GuiPath + '.gui') -ItemType 'File' -Force
