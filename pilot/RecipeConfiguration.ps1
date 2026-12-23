. (Join-Path $PSScriptRoot 'BitLockerPolicy.ps1')

function Get-RecipeActions {
    $actions = [ordered]@{}
    if ($preferences.GitName) { $actions['Git name'] = { Set-GitPreference 'user.name' $preferences.GitName } }
    if ($preferences.GitEmail) { $actions['Git email'] = { Set-GitPreference 'user.email' $preferences.GitEmail } }
    if ($preferences.Distribution) { $actions['Default WSL distribution'] = { Set-WslPreference } }
    if ($preferences.LinuxUser) { $actions['Default Linux user'] = { Set-WslPreference -User } }
    if ($preferences.VsCodeSettings) { $actions['VS Code settings'] = { Set-CodeSettings } }
    if ($preferences.VsCodeExtensions) { $actions['VS Code extensions'] = { Install-CodeExtensions } }
    if ($preferences.Fonts) { $actions['User fonts'] = { Install-UserFonts } }
    if ($preferences.Chrome) { $actions['Chrome default browser'] = { Set-ChromeDefault } }
    if ($preferences.Sandbox -and 'Sandbox' -notin $selection) { $actions['Windows Sandbox'] = { Enable-RecipeSandbox } }
    if ($preferences.DeviceEncryption) { $actions['Device encryption settings'] = { Open-DeviceEncryption } }
    if ($preferences.BitLocker) { $actions['BitLocker startup password'] = { Start-RecipeBitLocker } }
    if ($preferences.Uac) { $actions['UAC notifications'] = { Set-RecipeUac } }
    if ($preferences.PowerShell) { $actions['Windows PowerShell script policy'] = { Set-RecipeExecutionPolicy } }
    return $actions
}

function Get-LocalRecipePath([string]$value, [string]$type) {
    if ($value -notmatch '^[A-Za-z]:\\' -or ! (Test-Path -LiteralPath $value -PathType $type)) {
        throw [IO.FileNotFoundException]::new("Local $type path is unavailable: $value. Check the configuration profile.")
    }
    $item = Get-Item -LiteralPath $value
    if ($item.PSDrive.DisplayRoot) { throw 'Use a local drive rather than a mapped network drive.' }
    return $item.FullName
}

function Get-RecipeCommand([string[]]$names, [string]$application) {
    $command = Get-Command -Name $names -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$command) { throw [IO.FileNotFoundException]::new("Install $application and make its CLI available on PATH, then retry.") }
    return $command.Source
}

function Invoke-RecipeCommand([string]$tool, [string[]]$arguments) {
    $output = & $tool @arguments
    $code = $LASTEXITCODE
    Write-StepDetail "$(Split-Path -Leaf $tool) returned exit code $code."
    if ($code -ne 0) { throw 'The command failed. Check the application and retry.' }
    return $output
}

function Find-GitExecutable {
    $registered = foreach ($scope in 'HKCU', 'HKLM') {
        $installation = Get-ItemProperty "${scope}:\SOFTWARE\GitForWindows" -ErrorAction SilentlyContinue
        if ($installation.InstallPath) { Join-Path $installation.InstallPath 'cmd\git.exe' }
    }
    $installed = @($registered | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -Unique)
    if ($installed.Count -gt 1) { throw 'Multiple Git for Windows installations were detected. Review which one to use.' }
    if ($installed.Count -eq 1) { return $installed[0] }
    return (Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}

function Set-GitPreference([string]$key, [string]$value) {
    if ($value -match '["\r\n]') { throw 'Enter a single-line Git identity without double quotes.' }
    if ($result.Git -eq 'Planned') {
        Write-StepDetail "Proposed after Git setup: $value"
        return 'Planned'
    }
    if ($result.Git -in 'Restart', 'Failed', 'Action') {
        Write-StepDetail 'Complete Git setup before applying Git preferences.'
        return 'Blocked'
    }
    $git = Find-GitExecutable
    if (!$git) { throw [IO.FileNotFoundException]::new('Select Git in Components to install it from the offline bundle.') }
    $old = & $git config --global --get $key
    if ($LASTEXITCODE -notin 0, 1) { throw "Git could not read $key." }
    $currentValue = if ($old) { $old } else { 'Not set' }
    Write-StepDetail "Current: $currentValue"
    Write-StepDetail "Proposed: $value"
    if ($old -ceq $value) { return 'Ready' }
    if (!$Apply) { return 'Planned' }
    Invoke-RecipeCommand $git @('config', '--global', '--', $key, $value) | Out-Null
    return 'Ready'
}

function Set-WslPreference([switch]$User) {
    $target = $preferences.Distribution
    if (!$target -or $target.StartsWith('-') -or $target -match '[\r\n"]') { throw 'Enter a valid registered WSL distribution name.' }
    $registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    $found = @(Get-ChildItem $registry -ErrorAction SilentlyContinue | Get-ItemProperty)
    $distribution = @($found | Where-Object DistributionName -EQ $target)
    if ($distribution.Count -ne 1 -or $result.WSL -in 'Restart', 'Failed', 'Action') {
        Write-StepDetail "Waiting for one registered distribution named $target and a ready WSL installation."
        return 'Action'
    }
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    if (!$User) {
        $defaultId = (Get-ItemProperty $registry).DefaultDistribution
        $default = $found | Where-Object PSChildName -EQ $defaultId
        Write-StepDetail "Current: $($default.DistributionName). Proposed: $target."
        if ($defaultId -eq $distribution[0].PSChildName) { return 'Ready' }
        if (!$Apply) { return 'Planned' }
        Invoke-RecipeCommand $wsl @('--set-default', $target) | Out-Null
        return 'Ready'
    }
    $username = $preferences.LinuxUser
    if ($username -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$' -or $username -eq 'root') {
        throw 'Enter a valid non-root Linux username.'
    }
    Write-StepDetail "Current default UID: $($distribution[0].DefaultUid). Proposed: $username in $target."
    if (!$Apply) { return 'Planned' }
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $uid = & $wsl --distribution $target --user root --exec id -u -- $username 2>$null }
    finally { $ErrorActionPreference = $oldPreference }
    if ($LASTEXITCODE -ne 0) {
        Write-StepDetail "Finish creating $username in the Linux console, then retry. Linux passwords are entered inside WSL."
        if (!$ResumingPreferences) {
            Start-Process $wsl -ArgumentList @('--distribution', ('"{0}"' -f $target), '--user', 'root', '--exec', '/usr/sbin/adduser', $username)
        }
        return 'Action'
    }
    if ($uid -eq [string]$distribution[0].DefaultUid) { return 'Ready' }
    Invoke-RecipeCommand $wsl @('--manage', $target, '--set-default-user', $username) | Out-Null
    return 'Ready'
}

function Set-CodeSettings {
    $source = Get-LocalRecipePath $preferences.VsCodeSettings 'Leaf'
    $directory = Join-Path $env:APPDATA 'Code\User'
    $destination = Join-Path $directory 'settings.json'
    if ([IO.Path]::GetExtension($source) -notin '.json', '.jsonc') { throw 'Select a JSON or JSONC settings file.' }
    $exists = Test-Path -LiteralPath $destination -PathType Leaf
    Write-StepDetail "Proposed source: $source. Destination: $destination."
    if ($exists) {
        if ((Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $destination).Hash) { return 'Ready' }
        Write-StepDetail 'The existing VS Code settings file will be replaced and backed up beside the new file.'
    }
    if (!$Apply) { return 'Planned' }
    if (Get-Process -Name Code -ErrorAction SilentlyContinue) {
        Write-StepDetail 'Close VS Code before replacing its settings, then retry.'
        return 'Action'
    }
    [IO.Directory]::CreateDirectory($directory) | Out-Null
    $temporary = Join-Path $directory ([guid]::NewGuid().ToString() + '.tmp')
    try {
        [IO.File]::Copy($source, $temporary)
        if ($exists) { [IO.File]::Replace($temporary, $destination, "$destination.$([guid]::NewGuid()).bak") }
        else { [IO.File]::Move($temporary, $destination) }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
    return 'Ready'
}

function Install-CodeExtensions {
    $folder = Get-LocalRecipePath $preferences.VsCodeExtensions 'Container'
    $extensions = @(Get-ChildItem -LiteralPath $folder -Filter '*.vsix' -File)
    if (!$extensions.Count) { throw [IO.FileNotFoundException]::new("No VSIX files were found in $folder.") }
    foreach ($extension in $extensions) { Write-StepDetail "Local extension package: $($extension.Name)" }
    $codeStatus = $result['Visual Studio Code']
    if ($codeStatus -eq 'Planned') {
        Write-StepDetail 'Apply extension packages after Visual Studio Code installs.'
        return 'Planned'
    }
    if ($codeStatus -and $codeStatus -ne 'Ready') {
        Write-StepDetail 'Waiting for Visual Studio Code setup.'
        return 'Blocked'
    }
    $registered = Get-RegisteredPackage $packages.vscode
    $cli = if ($registered.InstallLocation) {
        $candidate = Join-Path $registered.InstallLocation 'bin\code.cmd'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $candidate }
    }
    if (!$cli) { $cli = Get-RecipeCommand 'code.cmd' 'Visual Studio Code' }
    if (!$Apply) { return 'Planned' }
    foreach ($extension in $extensions) {
        if ($extension.FullName -match '[%!"&|<>^()\r\n]') { throw 'Use a VSIX path without command-shell metacharacters.' }
        Invoke-RecipeCommand $cli @('--install-extension', $extension.FullName) | Out-Null
    }
    return 'Ready'
}

function Install-UserFonts {
    $source = Get-LocalRecipePath $preferences.Fonts 'Container'
    $fonts = @(Get-ChildItem -LiteralPath $source -File | Where-Object Extension -In '.ttf', '.otf')
    if (!$fonts.Count) { throw [IO.FileNotFoundException]::new("No TTF or OTF fonts were found in $source.") }
    $destination = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
    $registry = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts'
    foreach ($font in $fonts) {
        Write-StepDetail "User font: $($font.Name)"
        $file = Join-Path $destination $font.Name
        if ((Test-Path -LiteralPath $file) -and (Get-FileHash -LiteralPath $file).Hash -ne (Get-FileHash -LiteralPath $font.FullName).Hash) {
            throw "A different user font already uses the file name $($font.Name). Resolve it before retrying."
        }
    }
    if (!$Apply) { return 'Planned' }
    New-Item -Path $registry -Force | Out-Null
    [IO.Directory]::CreateDirectory($destination) | Out-Null
    foreach ($font in $fonts) {
        $file = Join-Path $destination $font.Name
        if (!(Test-Path -LiteralPath $file)) { [IO.File]::Copy($font.FullName, $file) }
        $type = if ($font.Extension -eq '.otf') { 'OpenType' } else { 'TrueType' }
        New-ItemProperty -Path $registry -Name "$($font.BaseName) ($type)" -Value $file -PropertyType String -Force | Out-Null
    }
    Write-StepDetail 'Sign out and sign in to refresh font availability.'
    return 'Ready'
}

function Set-ChromeDefault {
    $registration = foreach ($scope in 'HKCU', 'HKLM') {
        $key = Get-ItemProperty "${scope}:\Software\RegisteredApplications" -ErrorAction SilentlyContinue
        if ($key.'Google Chrome') { $scope; break }
    }
    if (!$registration) { throw [IO.FileNotFoundException]::new('Install and register Google Chrome, then retry.') }
    $http = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\http\UserChoice' -ErrorAction SilentlyContinue).ProgId
    $https = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -ErrorAction SilentlyContinue).ProgId
    $capabilities = (Get-ItemProperty "${registration}:\Software\RegisteredApplications").'Google Chrome'
    $associations = Get-ItemProperty "${registration}:\$capabilities\URLAssociations"
    Write-StepDetail "Current HTTP: $http. Current HTTPS: $https. Proposed: Google Chrome."
    if ($http -and $https -and $http -eq $associations.http -and $https -eq $associations.https) { return 'Ready' }
    Write-StepDetail 'Choose Set default on the Chrome page in Windows Settings.'
    if (!$Apply) { return 'Planned' }
    $parameter = if ($registration -eq 'HKCU') { 'registeredAppUser' } else { 'registeredAppMachine' }
    if (!$ResumingPreferences) { Start-Process "ms-settings:defaultapps?$parameter=Google%20Chrome" }
    return 'Action'
}

function Set-GreenshotPreferences([string]$executable) {
    $folder = Join-Path $env:APPDATA 'Greenshot'
    $ini = Join-Path $folder 'greenshot.ini'
    $keyboard = 'HKCU:\Control Panel\Keyboard'
    $snipping = (Get-ItemProperty -LiteralPath $keyboard -Name PrintScreenKeyForSnippingEnabled -ErrorAction SilentlyContinue).PrintScreenKeyForSnippingEnabled
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $startupApproval = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
    $startup = '"{0}"' -f $executable
    $currentStartup = (Get-ItemProperty -LiteralPath $runKey -Name Greenshot -ErrorAction SilentlyContinue).Greenshot
    $approval = (Get-ItemProperty -LiteralPath $startupApproval -Name Greenshot -ErrorAction SilentlyContinue).Greenshot
    if (!('NavWin.RecipeHotkey' -as [type])) {
        Add-Type -Namespace NavWin -Name RecipeHotkey -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError=true)]
public static extern bool RegisterHotKey(System.IntPtr window, int id, uint modifiers, uint key);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool UnregisterHotKey(System.IntPtr window, int id);
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
public static extern uint GetPrivateProfileString(string section, string key, string defaultValue, System.Text.StringBuilder value, uint size, string file);
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode, SetLastError=true)]
public static extern bool WritePrivateProfileString(string section, string key, string value, string file);
'@
    }
    $value = [Text.StringBuilder]::new(256)
    [void][NavWin.RecipeHotkey]::GetPrivateProfileString('Core', 'RegionHotkey', '', $value, $value.Capacity, $ini)
    $region = $value.ToString()
    $startupDisabled = $approval -and $approval[0] -in 3, 7
    Write-StepDetail 'Greenshot will start at Windows sign-in and use Print Screen for region capture.'
    if ($currentStartup -eq $startup -and !$startupDisabled -and $snipping -eq 0 -and $region -eq 'PrintScreen') { return 'Ready' }
    if (!$Apply) { return 'Planned' }

    if ($currentStartup -ne $startup) {
        if (!(Test-Path -LiteralPath $runKey)) { New-Item -Path $runKey -Force | Out-Null }
        New-ItemProperty -LiteralPath $runKey -Name Greenshot -PropertyType String -Value $startup -Force | Out-Null
    }
    if ($startupDisabled) { Remove-ItemProperty -LiteralPath $startupApproval -Name Greenshot }

    $sessionId = (Get-Process -Id $PID).SessionId
    $running = Get-Process -Name Greenshot -ErrorAction SilentlyContinue | Where-Object SessionId -EQ $sessionId
    if ($region -ne 'PrintScreen' -and $running) {
        Write-StepDetail 'Greenshot is running with a different shortcut. Exit it from the notification area, then retry.'
        return 'Action'
    }
    if ($snipping -eq 0 -and !$running) {
        if (![NavWin.RecipeHotkey]::RegisterHotKey([IntPtr]::Zero, 1, 0, 0x2c)) {
            Write-StepDetail 'Print Screen is in use. Release the shortcut in the other app and retry.'
            return 'Action'
        }
        [void][NavWin.RecipeHotkey]::UnregisterHotKey([IntPtr]::Zero, 1)
    }
    if ($region -ne 'PrintScreen') {
        [IO.Directory]::CreateDirectory($folder) | Out-Null
        if (![NavWin.RecipeHotkey]::WritePrivateProfileString('Core', 'RegionHotkey', 'PrintScreen', $ini)) {
            throw 'Greenshot preferences could not be saved.'
        }
    }
    if ($snipping -ne 0) {
        New-ItemProperty -LiteralPath $keyboard -Name PrintScreenKeyForSnippingEnabled -PropertyType DWord -Value 0 -Force | Out-Null
        Write-StepDetail 'Print Screen will switch from Windows Snipping Tool to Greenshot at the next sign-in.'
    }
    return 'Ready'
}

function Write-T3SettingsFile([string]$path, [string]$content) {
    $folder = Split-Path -Parent $path
    [IO.Directory]::CreateDirectory($folder) | Out-Null
    $temporary = Join-Path $folder ([guid]::NewGuid().ToString() + '.tmp')
    try {
        [IO.File]::WriteAllText($temporary, $content)
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($temporary, $path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $path) }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Set-T3ServiceTaskElevation([string]$taskName, [bool]$restart) {
    $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
    $changed = $task.Principal.RunLevel -ne 'Highest'
    if ($changed) {
        $task.Principal.RunLevel = 'Highest'
        Set-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction Stop
    }
    if ($task.Principal.RunLevel -ne 'Highest') { throw 'T3 Code service task elevation could not be verified.' }
    if (($changed -or $restart) -and $task.State -eq 'Running') { Stop-ScheduledTask -InputObject $task -ErrorAction Stop }
    if ($changed -or $restart -or $task.State -ne 'Running') {
        Start-ScheduledTask -InputObject $task -ErrorAction Stop
    }
    return $task
}

function Set-T3LanFirewallRule($task) {
    $action = $task.Actions | Select-Object -First 1
    $program = $action.Execute
    # T3 wraps the service executable in conhost.exe on Windows.
    if ($action.Arguments -match '^--headless\s+"([^"]+\.exe)"\s+') { $program = $Matches[1] }
    if (!$program -or !(Test-Path -LiteralPath $program -PathType Leaf)) {
        throw 'Could not identify the T3 service executable for the Windows Firewall rule.'
    }
    $rule = @{
        Name = "nav-win-$($task.TaskName)-lan"
        Direction = 'Inbound'
        Action = 'Allow'
        Enabled = 'True'
        Profile = 'Any'
        Protocol = 'TCP'
        Program = $program
        RemoteAddress = 'LocalSubnet'
    }
    if (Get-NetFirewallRule -Name $rule.Name -ErrorAction SilentlyContinue) {
        Set-NetFirewallRule @rule -ErrorAction Stop | Out-Null
    } else {
        New-NetFirewallRule @rule -DisplayName 'nav-win T3 Code local network' -ErrorAction Stop | Out-Null
    }
}

function Start-T3LanService([string]$cli) {
    $homePath = if ($env:T3CODE_HOME) { $env:T3CODE_HOME } else { Join-Path $env:USERPROFILE '.t3' }
    $file = Join-Path $homePath 'service.env'
    $settings = if (Test-Path -LiteralPath $file -PathType Leaf) { [IO.File]::ReadAllText($file) } else { '' }
    $hostOverride = '(?m)^[ \t]*(?:export[ \t]+)?T3CODE_HOST[ \t]*=[^\r\n]*(?:\r?\n|$)'
    $desktopFile = Join-Path $env:USERPROFILE '.t3\userdata\desktop-settings.json'
    $desktopSettings = if (Test-Path -LiteralPath $desktopFile -PathType Leaf) {
        [IO.File]::ReadAllText($desktopFile) | ConvertFrom-Json
    } else { [pscustomobject]@{} }
    if ($desktopSettings -isnot [pscustomobject]) { throw 'T3 Code desktop settings must contain a JSON object.' }
    Write-StepDetail 'Set localEnvironmentEnabled to false so the desktop client uses the server.'
    Write-StepDetail 'Configure the T3 Code service task to run with highest privileges for this Windows account.'
    $removedHost = $settings -match $hostOverride
    if ($removedHost) { Write-T3SettingsFile $file ([regex]::Replace($settings, $hostOverride, '')) }

    Invoke-RecipeCommand $cli @('up', '--lan', '--yes') | Write-StepOutput
    $status = (Invoke-RecipeCommand $cli @('status', '--json')) -join [Environment]::NewLine | ConvertFrom-Json
    if (!$status.service.installed -or $status.service.otherBaseDir -or
        $status.lan.enabled -ne $true -or $null -ne $status.lan.hostOverride) {
        throw 'T3 Code did not confirm an installed service with LAN access enabled.'
    }
    $task = Set-T3ServiceTaskElevation "t3code-$env:USERDOMAIN-$env:USERNAME" $removedHost
    Set-T3LanFirewallRule $task
    if ($desktopSettings.localEnvironmentEnabled -isnot [bool] -or $desktopSettings.localEnvironmentEnabled) {
        $desktopSettings | Add-Member -NotePropertyName localEnvironmentEnabled -NotePropertyValue $false -Force
        Write-T3SettingsFile $desktopFile ($desktopSettings | ConvertTo-Json -Depth 100)
    }
    Write-StepDetail 'Verified LAN access is enabled and allowed through Windows Firewall from the local subnet. Reopen the desktop client to use the updated setting.'
    return 'Ready'
}

function Enable-RecipeSandbox {
    $name = 'Containers-DisposableClientVM'
    $feature = Get-WindowsOptionalFeature -Online -FeatureName $name
    $state = $feature.State.ToString()
    Write-StepDetail "Current: $state. Proposed: Enabled."
    if ($state -eq 'Enabled') { return 'Ready' }
    if ($state -eq 'EnablePending') { return 'Restart' }
    if ($state -ne 'Disabled') { throw "Windows Sandbox needs review in Windows Features (state: $state)." }
    $system = Get-CimInstance Win32_ComputerSystem
    $cpu = @(Get-CimInstance Win32_Processor)
    $isVm = $system.Model -match 'Virtual Machine|VMware|VirtualBox|KVM|HVM domU'
    $cores = if ($isVm) { $system.NumberOfLogicalProcessors } else { ($cpu | Measure-Object NumberOfCores -Sum).Sum }
    $ram = ($system.TotalPhysicalMemory / 1GB).ToString('0.00')
    $blocked = $false
    if ($cores -gt 0 -and $cores -lt 2) {
        Write-StepDetail "Windows reports $cores CPU core or virtual CPU. Sandbox requires at least two."
        $blocked = $true
    }
    if (!$system.HypervisorPresent -and !($cpu | Where-Object VirtualizationFirmwareEnabled)) {
        Write-StepDetail 'Windows could not detect hardware virtualization. On a VM, check nested virtualization on the host.'
        $blocked = $true
    }
    if ($system.TotalPhysicalMemory -lt 4GB) {
        Write-StepDetail "Windows reports $ram GiB of usable RAM. Configure at least 4 GB of VM startup or installed RAM. Windows will check the optional feature when enabled."
    }
    if ($blocked) { return 'Action' }
    if (!$Apply) { return 'Planned' }
    $enabled = Enable-WindowsOptionalFeature -Online -FeatureName $name -All -NoRestart -WarningAction SilentlyContinue
    if ($enabled.RestartNeeded) { return 'Restart' }
    if ((Get-WindowsOptionalFeature -Online -FeatureName $name).State.ToString() -ne 'Enabled') { throw 'Windows Sandbox did not become enabled.' }
    return 'Ready'
}

function Open-DeviceEncryption {
    $volume = Get-BitLockerVolume -MountPoint $env:SystemDrive
    Write-StepDetail "OS drive: $($volume.VolumeStatus). Protection: $($volume.ProtectionStatus)."
    Write-StepDetail 'Apply and verify opens the device encryption page in Windows Settings for review.'
    if ($Apply -and !$ResumingPreferences) { Start-Process 'ms-settings:deviceencryption' }
    return 'Review'
}

function Start-RecipeBitLocker {
    $volume = Get-BitLockerVolume -MountPoint $env:SystemDrive
    $types = @($volume.KeyProtector | Where-Object { $_ } | ForEach-Object { [string]$_.KeyProtectorType } | Sort-Object)
    $protectorList = if ($types.Count) { $types -join ', ' } else { 'None' }
    Write-StepDetail "OS drive: $($volume.VolumeStatus). Existing protectors: $protectorList."
    if ($volume.ProtectionStatus -eq 'On' -and ($types -join ',') -in 'Password', 'Password,RecoveryPassword') { return 'Ready' }
    if ($volume.VolumeStatus -ne 'FullyDecrypted' -or $types.Count -gt 0) {
        Write-StepDetail 'Existing encryption or protectors require manual review.'
        return 'Action'
    }
    $policyReady = Test-PasswordStartupPolicy
    $policyState = if ($policyReady) { 'Ready' } else { 'Needs configuration' }
    Write-StepDetail "Current startup policy: $policyState."
    Write-StepDetail 'Proposed: configure local policy to allow BitLocker without TPM, with all four TPM startup options set to Allow.'
    Write-StepDetail 'Choose startup password only or save a separate recovery password before starting Used Space Only encryption.'
    $devicePolicy = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\BitLocker' -ErrorAction SilentlyContinue
    $managed = (Get-CimInstance Win32_ComputerSystem).PartOfDomain -or
        @($devicePolicy.PSObject.Properties | Where-Object { $_.Name -like '*_ProviderSet' -and $_.Value -eq 1 }).Count -gt 0
    if (!$policyReady -and $managed) {
        Write-StepDetail 'An organization may manage BitLocker on this computer. Ask its administrator to set the startup policy.'
        return 'Action'
    }
    if (!$Apply) { return 'Planned' }
    if (!$policyReady) {
        Set-PasswordStartupPolicy
        Write-StepDetail 'The local BitLocker startup policy is configured and verified.'
    }
    if ($result.Values -contains 'Restart') {
        Write-StepDetail 'Finish the pending Windows restart before starting interactive encryption setup.'
        return 'Action'
    }
    Write-StepDetail 'Continue in the nav-win BitLocker wizard.'
    return 'BitLockerSetup'
}

function Set-RecipeUac {
    $path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $current = Get-ItemProperty -LiteralPath $path
    Write-StepDetail "Current administrator prompt: $($current.ConsentPromptBehaviorAdmin). Proposed: Never notify."
    if ($current.ConsentPromptBehaviorAdmin -eq 0 -and $current.PromptOnSecureDesktop -eq 0) { return 'Ready' }
    if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
        Write-StepDetail 'Review UAC with the organization that manages this domain-joined PC.'
        return 'Action'
    }
    if (!$Apply) { return 'Planned' }
    Set-ItemProperty -LiteralPath $path -Name ConsentPromptBehaviorAdmin -Value 0 -Type DWord
    Set-ItemProperty -LiteralPath $path -Name PromptOnSecureDesktop -Value 0 -Type DWord
    return 'Ready'
}

function Set-RecipeExecutionPolicy {
    $policies = Get-ExecutionPolicy -List
    $current = ($policies | Where-Object Scope -EQ 'CurrentUser').ExecutionPolicy
    Write-StepDetail "Current user: $current. Proposed: Unrestricted for Windows PowerShell."
    if ($policies | Where-Object { $_.Scope -in 'MachinePolicy', 'UserPolicy' -and $_.ExecutionPolicy -ne 'Undefined' }) {
        Write-StepDetail 'Group Policy controls script execution. Review it with your administrator.'
        return 'Action'
    }
    if ($current -eq 'Unrestricted') { return 'Ready' }
    if (!$Apply) { return 'Planned' }
    # The runner starts with RemoteSigned at Process scope. Remove that temporary
    # override while the cmdlet writes and checks the explicitly selected user policy.
    $processPolicy = [Environment]::GetEnvironmentVariable('PSExecutionPolicyPreference', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('PSExecutionPolicyPreference', $null, 'Process')
        Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy Unrestricted -Force
    } finally {
        [Environment]::SetEnvironmentVariable('PSExecutionPolicyPreference', $processPolicy, 'Process')
    }
    if ((Get-ExecutionPolicy -Scope CurrentUser) -ne 'Unrestricted') { throw 'The user execution policy did not change.' }
    return 'Ready'
}
