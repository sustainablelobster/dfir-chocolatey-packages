[CmdletBinding()]
param([string]$Package = "evtxecmd", [switch]$Uninstall)

$ErrorActionPreference = 'Stop'

# Exercise the Chocolatey shim, not the unpacked file directly.
$shimPath = Join-Path $env:ChocolateyInstall 'bin\EvtxECmd.exe'
$toolDir = Join-Path $env:ChocolateyInstall 'lib\evtxecmd\tools'

if ($Uninstall) {
    if (Test-Path -LiteralPath $shimPath) { throw 'EvtxECmd shim survived uninstall' }
    if (Test-Path -LiteralPath $toolDir) {
        if (Get-ChildItem -LiteralPath $toolDir -Recurse -Filter 'EvtxECmd.exe') {
            throw 'EvtxECmd binary survived uninstall'
        }
    }
    return
}

if (-not (Test-Path -LiteralPath $shimPath)) { throw 'Missing EvtxECmd shim' }
$exe = @(Get-ChildItem -LiteralPath $toolDir -Recurse -Filter 'EvtxECmd.exe' -File)
if ($exe.Count -ne 1) { throw 'Expected exactly one installed EvtxECmd executable' }

# Generate a synthetic event on this disposable runner; export just that event.
$work = Join-Path $env:RUNNER_TEMP "evtx-smoke-$PID"
New-Item -ItemType Directory -Path $work | Out-Null
$provider = "DFIRPackageCI-$PID"
$fixture = Join-Path $work 'probe.evtx'
$csv = Join-Path $work 'probe.csv'

& eventcreate.exe /T INFORMATION /ID 100 /L APPLICATION /SO $provider /D 'Synthetic package CI test'
if ($LASTEXITCODE -ne 0) { throw 'Could not create synthetic test event' }
& wevtutil.exe epl Application $fixture "/q:*[System[Provider[@Name='$provider'] and EventID=100]]" /ow:true
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $fixture)) { throw 'Could not export test event' }

& $shimPath -f $fixture --csv $work --csvf 'probe.csv'
if ($LASTEXITCODE -ne 0) { throw "EvtxECmd exited with code $LASTEXITCODE" }
if (-not (Test-Path -LiteralPath $csv)) { throw 'EvtxECmd did not produce the expected CSV' }
$matches = @(Import-Csv -LiteralPath $csv | Where-Object { $_.EventId -eq '100' -and $_.Provider -eq $provider })
if ($matches.Count -lt 1) { throw 'EvtxECmd output did not contain the synthetic event' }
Write-Host "Smoke test passed: installed EvtxECmd parsed its synthetic event successfully"
