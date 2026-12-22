#Requires -Version 5.1
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BitLockerPolicy.ps1')

function Initialize-PasswordBitLocker {
    $mount = $env:SystemDrive
    if (!(Test-PasswordStartupPolicy)) {
        Write-Host 'The BitLocker startup policy is not effective. Return to nav-win and retry Apply and verify.'
        return
    }

    $volume = Get-BitLockerVolume -MountPoint $mount
    $types = @($volume.KeyProtector | Where-Object { $_ } | ForEach-Object { $_.KeyProtectorType.ToString() })
    if ($volume.VolumeStatus -ne 'FullyDecrypted' -or $types.Count -gt 0) {
        throw 'Existing encryption or protectors require review.'
    }

    $choice = Read-Host 'Type BACKUP to save a recovery password, or SKIP to use only your startup password (blank cancels)'
    if (!$choice) { return }
    $backup = $null
    if ($choice -eq 'BACKUP') {
        $folder = Read-Host 'Enter an existing local folder on a separate drive for the recovery password (blank cancels)'
        if (!$folder) { return }
        if ($folder -notmatch '^[A-Za-z]:\\' -or !(Test-Path -LiteralPath $folder -PathType Container)) {
            throw 'Choose an existing local folder.'
        }
        $backupFolder = Get-Item -LiteralPath $folder
        if ($backupFolder.PSDrive.DisplayRoot -or "$($backupFolder.PSDrive.Name):" -eq $mount) {
            throw 'Choose a separate local drive.'
        }
        for ($item = $backupFolder; $item; $item = $item.Parent) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw 'Choose a backup folder without redirected path components.'
            }
        }
        $backup = Join-Path $backupFolder.FullName "BitLocker-Recovery-$([guid]::NewGuid()).txt"
    } elseif ($choice -eq 'SKIP') {
        $policy = Get-ItemProperty -LiteralPath "HKLM:\$bitLockerPolicyKey" -ErrorAction SilentlyContinue
        if ($policy.OSRecoveryPassword -eq 1 -or $policy.OSRecoveryKey -eq 1 -or $policy.OSRequireActiveDirectoryBackup -eq 1) {
            throw 'The current BitLocker policy requires recovery information.'
        }
        Write-Host 'Without a recovery password, you may lose access if you forget the startup password or Windows requires recovery.'
    } else {
        throw 'Enter BACKUP or SKIP.'
    }
    if ((Read-Host "This will enable BitLocker on $mount. Type ENABLE to continue") -cne 'ENABLE') { return }

    $tool = Join-Path $env:SystemRoot 'System32\manage-bde.exe'
    $stream = if ($backup) { [IO.File]::Open($backup, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None) }
    try {
        & $tool -protectors -add $mount -password
        if ($LASTEXITCODE -ne 0) { throw "Could not add the startup password. Exit code: $LASTEXITCODE." }
        $updated = if ($backup) { Add-BitLockerKeyProtector -MountPoint $mount -RecoveryPasswordProtector }
            else { Get-BitLockerVolume -MountPoint $mount }
        $expected = if ($backup) { 'Password,RecoveryPassword' } else { 'Password' }
        $configuredTypes = @($updated.KeyProtector | ForEach-Object { [string]$_.KeyProtectorType } | Sort-Object)
        if (($configuredTypes -join ',') -ne $expected) {
            throw 'Unexpected protectors were reported. Encryption has not been started.'
        }
        if ($backup) {
            $recovery = $updated.KeyProtector | Where-Object KeyProtectorType -EQ 'RecoveryPassword'
            if ($recovery.RecoveryPassword -notmatch '^\d{6}(-\d{6}){7}$') {
                throw 'Could not confirm the recovery password. Encryption has not been started.'
            }
            $data = [Text.Encoding]::UTF8.GetBytes("$($recovery.KeyProtectorId)$([Environment]::NewLine)$($recovery.RecoveryPassword)")
            try {
                $stream.Write($data, 0, $data.Length)
                $stream.Flush($true)
            } finally {
                [Array]::Clear($data, 0, $data.Length)
            }
        }
    } finally {
        if ($stream) {
            $stream.Dispose()
            if ((Get-Item -LiteralPath $backup).Length -eq 0) { Remove-Item -LiteralPath $backup }
        }
    }

    if ($backup) { Write-Host "Recovery password saved to $backup" }
    & $tool -on $mount -UsedSpaceOnly
    if ($LASTEXITCODE -notin 0, 3010) { throw "Could not enable BitLocker. Exit code: $LASTEXITCODE." }
    Write-Host 'Restart when Windows requests it and verify that the startup password unlocks the drive.'
}

$mutex = [Threading.Mutex]::new($false, 'Global\nav-win-bitlocker-setup')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another nav-win BitLocker setup is active.' }
    Initialize-PasswordBitLocker
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
