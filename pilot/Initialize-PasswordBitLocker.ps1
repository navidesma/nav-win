#Requires -Version 5.1
#Requires -RunAsAdministrator
param([switch]$StatusOnly)

$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'BitLockerPolicy.ps1')

function Write-DriveStatus {
    $volume = Get-BitLockerVolume -MountPoint $env:SystemDrive
    [Console]::WriteLine("Windows drive ($env:SystemDrive) is $($volume.EncryptionPercentage)% encrypted ($($volume.VolumeStatus)). Protection: $($volume.ProtectionStatus).")
}

if ($StatusOnly) {
    Write-DriveStatus
    exit
}

function Initialize-PasswordBitLocker {
    $mount = $env:SystemDrive
    $folder = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::ReadLine()))
    $encryptedPassword = [Convert]::FromBase64String([Console]::ReadLine())
    if (!(Test-PasswordStartupPolicy)) {
        throw 'The startup policy is not effective. Return to nav-win and retry Apply and verify.'
    }
    $volume = Get-BitLockerVolume -MountPoint $mount
    if ($volume.VolumeStatus -ne 'FullyDecrypted' -or @($volume.KeyProtector | Where-Object { $_ }).Count) {
        throw 'Existing encryption or protectors require review.'
    }

    $backup = $null
    if ($folder) {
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
    } else {
        $policy = Get-ItemProperty -LiteralPath "HKLM:\$bitLockerPolicyKey" -ErrorAction SilentlyContinue
        if ($policy.OSRecoveryPassword -eq 1 -or $policy.OSRecoveryKey -eq 1 -or $policy.OSRequireActiveDirectoryBackup -eq 1) {
            throw 'The current BitLocker policy requires recovery information.'
        }
    }

    Add-Type -AssemblyName System.Security
    $password = [Security.SecureString]::new()
    $backupCreated = $false
    $created = @()
    $startingEncryption = $false
    try {
        $bytes = [Security.Cryptography.ProtectedData]::Unprotect(
            $encryptedPassword, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        try {
            for ($offset = 0; $offset -lt $bytes.Length; $offset += 2) {
                $password.AppendChar([char][BitConverter]::ToUInt16($bytes, $offset))
            }
            $password.MakeReadOnly()
        } finally {
            [Array]::Clear($bytes, 0, $bytes.Length)
        }

        if ($backup) {
            $stream = [IO.File]::Open($backup, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $backupCreated = $true
            try {
                $updated = Add-BitLockerKeyProtector -MountPoint $mount -RecoveryPasswordProtector
                $created += @($updated.KeyProtector | Where-Object KeyProtectorType -EQ 'RecoveryPassword')
                if ($created.Count -ne 1 -or $created[0].RecoveryPassword -notmatch '^\d{6}(-\d{6}){7}$') {
                    throw 'Could not confirm the recovery password. Encryption has not been started.'
                }
                $recovery = $created[0]
                $data = [Text.Encoding]::UTF8.GetBytes("$($recovery.KeyProtectorId)$([Environment]::NewLine)$($recovery.RecoveryPassword)")
                try {
                    $stream.Write($data, 0, $data.Length)
                    $stream.Flush($true)
                } finally {
                    [Array]::Clear($data, 0, $data.Length)
                }
            } finally {
                $stream.Dispose()
            }
        }

        try {
            $updated = Add-BitLockerKeyProtector -MountPoint $mount -PasswordProtector -Password $password
        } catch {
            throw 'Windows could not add the startup password. Check the effective BitLocker password policy and try again.'
        }
        $created += @($updated.KeyProtector | Where-Object KeyProtectorType -EQ 'Password')
        $expected = if ($backup) { 'Password,RecoveryPassword' } else { 'Password' }
        $configuredTypes = @($updated.KeyProtector | ForEach-Object { [string]$_.KeyProtectorType } | Sort-Object)
        if (($configuredTypes -join ',') -ne $expected) {
            throw 'Unexpected protectors were reported. Encryption has not been started.'
        }

        $startingEncryption = $true
        if ($backupCreated) { [Console]::WriteLine("Recovery password saved to $backup") }
        $tool = Join-Path $env:SystemRoot 'System32\manage-bde.exe'
        & $tool -on $mount -UsedSpaceOnly | Out-Null
        if ($LASTEXITCODE -notin 0, 3010) {
            throw "Could not enable BitLocker (exit code $LASTEXITCODE). Review the drive and its protectors before retrying."
        }
        [Console]::WriteLine('Restart Windows when prompted and verify that the startup password unlocks the drive.')
        Write-DriveStatus
    } catch {
        if (!$startingEncryption) {
            try {
                $current = Get-BitLockerVolume -MountPoint $mount
                if ($current.VolumeStatus -eq 'FullyDecrypted' -and $current.ProtectionStatus -eq 'Off') {
                    foreach ($protector in $created) {
                        Remove-BitLockerKeyProtector -MountPoint $mount -KeyProtectorId $protector.KeyProtectorId | Out-Null
                    }
                    if ($backupCreated) { Remove-Item -LiteralPath $backup }
                }
            } catch {
                [Console]::WriteLine('Could not finish rolling back setup. Review the existing drive protectors before retrying.')
                if ($backupCreated) { [Console]::WriteLine("Check the recovery file at $backup") }
            }
        }
        throw
    } finally {
        $password.Dispose()
    }
}

$mutex = [Threading.Mutex]::new($false, 'Global\nav-win-bitlocker-setup')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (!$locked) { throw 'Another nav-win BitLocker setup is active.' }
    Initialize-PasswordBitLocker
} catch {
    # Never send exception details or cmdlet objects across the UI boundary.
    $message = if ($_.FullyQualifiedErrorId -eq $_.Exception.Message) { $_.Exception.Message }
        else { 'Windows could not complete BitLocker setup. Refresh the drive status before retrying.' }
    [Console]::WriteLine($message)
    exit 1
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
