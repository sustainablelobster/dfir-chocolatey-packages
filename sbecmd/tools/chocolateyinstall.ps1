$ErrorActionPreference = 'Stop'

$toolsDir = "$(Split-Path -parent $MyInvocation.MyCommand.Definition)"
$packageArgs = @{
  packageName   = $env:ChocolateyPackageName
  unzipLocation = $toolsDir
  url           = 'https://download.ericzimmermanstools.com/net/SBECmd.zip'
  checksum      = '0edbd226b5a95ae504810dda3479bd0919cd38edc90ea8daf1a9d6d7b693f34d'
  checksumType  = 'sha256'
}

Install-ChocolateyZipPackage @packageArgs
