$script:pauseRequested = $false
$script:editRequested = $false
$script:skipName = $null
$script:controlRead = $null

function Read-InstallControl {
    while ($script:controlRead -and $script:controlRead.IsCompleted) {
        $command = try { $script:controlRead.GetAwaiter().GetResult() } catch [IO.IOException] { $null }
        if ($null -eq $command) {
            # The wizard went away. Finish the current step and stop at the boundary.
            $script:controlRead = $null
            $script:editRequested = $true
            break
        }
        $script:controlRead = $controlReader.ReadLineAsync()
        switch -Wildcard ($command) {
            'Pause' { $script:pauseRequested = $true }
            'Resume' { $script:pauseRequested = $false }
            'Edit' { $script:editRequested = $true }
            "Skip`t*" { $script:skipName = $command.Substring(5) }
        }
    }
}

function Wait-InstallBoundary {
    Read-InstallControl
    if ($script:pauseRequested -and !$script:editRequested) {
        Write-StepProgress 'Paused' ''
        while ($script:pauseRequested -and !$script:editRequested) {
            Start-Sleep -Milliseconds 100
            Read-InstallControl
        }
        if (!$script:editRequested) { Write-StepProgress 'Resumed' '' }
    }
    return !$script:editRequested
}

function Test-SkipRequested {
    Read-InstallControl
    return ($stepCanSkip -and $stepClock.Elapsed.TotalSeconds -ge 30 -and $script:skipName -eq $stepName)
}

function Assert-StepContinues {
    if (Test-SkipRequested) { throw [OperationCanceledException]::new('Skipped on request. Click Apply and verify to retry.') }
}

function Format-InstallCommand([string]$file, [string[]]$arguments) {
    $words = @($file) + $arguments
    return '& ' + (($words | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ' ')
}

function Stop-InstallProcess($process) {
    if ($process.HasExited) { return }
    $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
    $arguments = @('/PID', $process.Id, '/T', '/F')
    $terminator = Start-Process -FilePath $taskkill -ArgumentList $arguments -WindowStyle Hidden -PassThru
    try {
        if (!$terminator.WaitForExit(5000) -and !$terminator.HasExited) { $terminator.Kill() }
    } finally { $terminator.Dispose() }
    if (!$process.WaitForExit(5000)) { throw "Windows could not stop installer process $($process.Id)." }
}

function Receive-InstallOutput($streams) {
    foreach ($stream in $streams) {
        # Leave time to check skip and timeout while a command is producing output.
        for ($count = 0; $count -lt 100 -and $stream.Pending -and $stream.Pending.IsCompleted; $count++) {
            $line = $stream.Pending.GetAwaiter().GetResult()
            if ($null -eq $line) {
                $stream.Pending = $null
                break
            }
            $stream.Pending = $stream.Reader.ReadLineAsync()
            if ($stream.Live) { Write-StepDetail $line }
            else { $stream.Lines.Add($line) }
        }
    }
}

function Wait-InstallProcess($process, [int]$timeoutSeconds, $streams) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (!$process.WaitForExit(200)) {
        Receive-InstallOutput $streams
        $skip = Test-SkipRequested
        $timedOut = $timeoutSeconds -gt 0 -and $clock.Elapsed.TotalSeconds -ge $timeoutSeconds
        if (!$skip -and !$timedOut) { continue }
        Stop-InstallProcess $process
        if ($skip) { throw [OperationCanceledException]::new('Skipped on request. Click Apply and verify to retry.') }
        throw [TimeoutException]::new("The command timed out after $timeoutSeconds seconds.")
    }
    return $process.ExitCode
}

function New-InstallShell([string]$command) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $start.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' +
        [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    return $start
}

function Invoke-InstallShell([string]$command, [int]$timeoutSeconds, [switch]$LiveOutput, [switch]$QuietErrors) {
    $start = New-InstallShell ('[Console]::OutputEncoding = [Text.Encoding]::UTF8; $ProgressPreference = "SilentlyContinue"; ' + $command)
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Close()
        $stdout = @{
            Reader = $process.StandardOutput
            Pending = $process.StandardOutput.ReadLineAsync()
            Lines = [Collections.Generic.List[string]]::new()
            Live = $LiveOutput
        }
        $stderr = @{
            Reader = $process.StandardError
            Pending = $process.StandardError.ReadLineAsync()
            Lines = [Collections.Generic.List[string]]::new()
            Live = !$QuietErrors
        }
        $streams = @($stdout, $stderr)
        try {
            $code = Wait-InstallProcess $process $timeoutSeconds $streams
        } finally {
            # A detached child can keep a pipe open after the command has exited.
            $drain = [Diagnostics.Stopwatch]::StartNew()
            do {
                Receive-InstallOutput $streams
                if (!$stdout.Pending -and !$stderr.Pending) { break }
                Start-Sleep -Milliseconds 20
            } while ($drain.ElapsedMilliseconds -lt 500)
        }
        return [pscustomobject]@{ ExitCode = $code; Output = $stdout.Lines }
    } finally { $process.Dispose() }
}

function Invoke-InstallCommand([string]$file, [string[]]$arguments, [int]$timeoutSeconds = 0,
    [switch]$LiveOutput, [int[]]$successCodes = @(0)) {
    Assert-StepContinues
    $command = Format-InstallCommand $file $arguments
    Write-StepDetail "PowerShell: $command"
    $shellCommand = '$ErrorActionPreference = "Continue"; $global:LASTEXITCODE = 1; ' + $command + '; exit $LASTEXITCODE'
    $invocation = Invoke-InstallShell $shellCommand $timeoutSeconds -LiveOutput:$LiveOutput
    Write-StepDetail "$(Split-Path -Leaf $file) returned exit code $($invocation.ExitCode)."
    if ($invocation.ExitCode -notin $successCodes) {
        $invocation.Output | Write-StepOutput
        throw "The command returned exit code $($invocation.ExitCode)."
    }
    return $invocation.Output
}
