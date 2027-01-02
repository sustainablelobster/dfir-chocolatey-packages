function Invoke-Tool([string[]]$Arguments, [string]$Expected) {
    # Both smoke scripts resolve the executable, working directory and shim first.
    # Use Process directly because Windows PowerShell can lose Start-Process exit codes.
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $shim
    $start.Arguments = $Arguments -join ' '
    $start.WorkingDirectory = $exe.DirectoryName
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $run = New-Object System.Diagnostics.Process
    $run.StartInfo = $start
    try {
        if (-not $run.Start()) { throw "Could not start $($entry.exe)" }
        $stdout = $run.StandardOutput.ReadToEndAsync()
        $stderr = $run.StandardError.ReadToEndAsync()
        if (-not $run.WaitForExit(60000)) {
            $run.Kill()
            throw "Tool timed out: $($entry.exe) $($Arguments -join ' ')"
        }
        $run.WaitForExit()
        $code = $run.ExitCode
        $txt = $stdout.GetAwaiter().GetResult() + [Environment]::NewLine + $stderr.GetAwaiter().GetResult()
        Write-Host $txt
        if ($code -ne 0 -or $txt -match '(?i)you must install or update .NET|framework.*not found|could not load file or assembly|unhandled exception|failed to load') {
            throw "Runtime launch failed: $($entry.exe), exit $code"
        }
        if ($txt -notmatch $Expected) { throw "Unexpected runtime output from $($entry.exe)" }
    } finally {
        $run.Dispose()
    }
}
