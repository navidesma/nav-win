. (Join-Path $PSScriptRoot 'BitLockerPolicy.ps1')

function Get-RecipeActions {
    $actions = [ordered]@{}
    if ($preferences.GitName) { $actions['Git name'] = { Set-GitPreference 'user.name' $preferences.GitName } }
    if ($preferences.GitEmail) { $actions['Git email'] = { Set-GitPreference 'user.email' $preferences.GitEmail } }
    if ($preferences.Chrome) { $actions['Chrome default browser'] = { Set-ChromeDefault } }
    if ($preferences.Sandbox -and 'Sandbox' -notin $selection) { $actions['Windows Sandbox'] = { Enable-RecipeSandbox } }
    if ($preferences.DeviceEncryption) { $actions['Device encryption settings'] = { Open-DeviceEncryption } }
    if ($preferences.BitLocker) { $actions['BitLocker startup password'] = { Start-RecipeBitLocker } }
    if ($preferences.Uac) { $actions['UAC notifications'] = { Set-RecipeUac } }
    if ($preferences.PowerShell) { $actions['Windows PowerShell script policy'] = { Set-RecipeExecutionPolicy } }
    return $actions
}

function Get-RecipeCommand([string[]]$names, [string]$application) {
    $command = Get-Command -Name $names -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$command) { throw [IO.FileNotFoundException]::new("Install $application and make its CLI available on PATH, then retry.") }
    return $command.Source
}

function Invoke-RecipeCommand([string]$tool, [string[]]$arguments) {
    if ($stepCanSkip) { return Invoke-InstallCommand $tool $arguments }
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

function Get-RecipeInventory {
    $inventory = [pscustomobject]@{ Git = $null; Uac = $null; PowerShell = $null }
    try {
        $git = Find-GitExecutable
        if ($git) {
            $identity = [ordered]@{}
            foreach ($field in 'Name', 'Email') {
                $key = 'user.' + $field.ToLowerInvariant()
                $command = Format-InstallCommand $git @('config', '--global', '--get', $key)
                $query = Invoke-InstallShell ($command + '; exit $LASTEXITCODE') 6 -QuietErrors
                if ($query.ExitCode -notin 0,1) { throw 'Could not read the global Git identity.' }
                $identity[$field] = if ($query.ExitCode -eq 0) { $query.Output -join ' ' }
            }
            $inventory.Git = [pscustomobject]$identity
        }
    } catch { }
    try {
        $uac = Get-UacSettings
        $inventory.Uac = if ($uac.EnableLUA -eq 0) { 'Disabled' }
            elseif (Test-UacNeverNotify $uac) { 'Never notify' }
            elseif ($uac.ConsentPromptBehaviorAdmin -eq 0) { 'Administrator elevation without a prompt' }
            elseif ($null -ne $uac.ConsentPromptBehaviorAdmin) {
                if ($uac.PromptOnSecureDesktop -eq 1) { 'Notifications on the secure desktop' }
                else { 'Notifications on' }
            }
    } catch { }
    try {
        $inventory.PowerShell = Format-ExecutionPolicyStatus (Get-ExecutionPolicy -List)
    } catch { }
    return $inventory
}

function Set-GitPreference([string]$key, [string]$value) {
    if ($value -match '["\r\n]') { throw 'Enter a single-line Git identity without double quotes.' }
    if ($result.Git -eq 'Planned') {
        Write-StepDetail "Proposed after Git setup: $value"
        return 'Planned'
    }
    if ($result.Git -in 'Restart', 'Failed', 'Action', 'Skipped') {
        Write-StepDetail 'Complete Git setup before applying Git preferences.'
        return 'Blocked'
    }
    $git = Find-GitExecutable
    if (!$git) { throw [IO.FileNotFoundException]::new('Select Git in Components to install it from the offline bundle.') }
    # Git must not inherit the input pipe used by Pause, Resume, and Skip.
    $old = Invoke-InstallCommand $git @('config', '--global', '--get', $key) 15 -SuccessCodes 0,1
    $currentValue = if ($old) { $old } else { 'Not set' }
    Write-StepDetail "Current: $currentValue"
    Write-StepDetail "Proposed: $value"
    if ($old -ceq $value) { return 'Ready' }
    if (!$Apply) { return 'Planned' }
    Invoke-InstallCommand $git @('config', '--global', '--', $key, $value) 15 | Out-Null
    return 'Ready'
}

function Get-ChromeDefaultRegistration {
    foreach ($scope in 'HKCU', 'HKLM') {
        $key = Get-ItemProperty "${scope}:\Software\RegisteredApplications" -ErrorAction SilentlyContinue
        $capabilities = $key.'Google Chrome'
        if (!$capabilities) { continue }
        $associations = Get-ItemProperty "${scope}:\$capabilities\URLAssociations" -ErrorAction SilentlyContinue
        if ($associations.http -and $associations.https) {
            return [pscustomobject]@{ Scope = $scope; Http = $associations.http; Https = $associations.https }
        }
    }
}

function Set-ChromeDefault {
    $registration = Get-ChromeDefaultRegistration
    if (!$registration -and $result['Google Chrome'] -eq 'Planned') {
        Write-StepDetail 'Choose Chrome as the default in Windows Settings after Chrome installs.'
        return 'Planned'
    }
    if (!$registration -and $result['Google Chrome'] -in 'Restart', 'Failed', 'Action', 'Blocked') {
        Write-StepDetail 'Complete Chrome setup before choosing it as the default browser.'
        return 'Blocked'
    }
    if (!$registration) {
        Write-StepDetail 'Select Google Chrome on Apps or register an existing Chrome installation, then retry.'
        return 'Action'
    }
    $http = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\http\UserChoice' -ErrorAction SilentlyContinue).ProgId
    $https = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -ErrorAction SilentlyContinue).ProgId
    Write-StepDetail "Current HTTP: $http. Current HTTPS: $https. Proposed: Google Chrome."
    if ($http -eq $registration.Http -and $https -eq $registration.Https) { return 'Ready' }
    Write-StepDetail 'Choose Set default on the Chrome page in Windows Settings.'
    if (!$Apply) { return 'Planned' }
    $parameter = if ($registration.Scope -eq 'HKCU') { 'registeredAppUser' } else { 'registeredAppMachine' }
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

function Get-T3ServiceTask {
    Get-ScheduledTask -TaskPath '\' -TaskName "t3code-$env:USERDOMAIN-$env:USERNAME" -ErrorAction SilentlyContinue
}

function Get-T3TaskProgram($task) {
    $action = $task.Actions | Select-Object -First 1
    # T3 wraps the service executable in conhost.exe on Windows.
    if ($action.Arguments -match '^--headless\s+(?:"([^"]+\.exe)"|([^\s"]+\.exe))\s+') {
        $program = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
        return [Environment]::ExpandEnvironmentVariables($program)
    }
    if ($action.Execute) { return [Environment]::ExpandEnvironmentVariables($action.Execute) }
}

function Get-T3BaseDirArgument([string]$arguments) {
    if ($arguments -notmatch '(?:^|\s)"?--base-dir"?\s+(?:"([^"]+)"|([^\s"]+))(?=\s|$)') { return }
    $baseDir = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
    try {
        if ([IO.Path]::IsPathRooted($baseDir)) { return [IO.Path]::GetFullPath($baseDir).TrimEnd('\', '/') }
    } catch [ArgumentException], [NotSupportedException], [IO.PathTooLongException] { return }
}

function Test-T3TaskHome($task, [string]$homePath) {
    $account = [Security.Principal.WindowsIdentity]::GetCurrent()
    if ($task.Principal.UserId -notin $account.Name, $account.User.Value, $env:USERNAME) { return $false }
    if (@($task.Actions).Count -ne 1) { return $false }
    return (Get-T3BaseDirArgument $task.Actions[0].Arguments) -eq $homePath.TrimEnd('\', '/')
}

function Find-T3RunningServiceConflict([string]$homePath, [string]$expectedProgram) {
    $processes = Get-CimInstance -ClassName Win32_Process -Filter "Name = 't3.exe'" -ErrorAction SilentlyContinue
    foreach ($process in $processes) {
        if ($process.ExecutablePath -and $process.ExecutablePath -ne $expectedProgram -and
            $process.CommandLine -match '(?:^|\s)"?__service-launcher"?(?=\s|$)' -and
            (Get-T3BaseDirArgument $process.CommandLine) -eq $homePath.TrimEnd('\', '/')) {
            return $process.ExecutablePath
        }
    }
}

function Initialize-T3ServiceTask($task) {
    $changed = $task.Principal.RunLevel -ne 'Highest'
    if ($changed) {
        $task.Principal.RunLevel = 'Highest'
        Set-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
        $task = Get-ScheduledTask -TaskPath '\' -TaskName $task.TaskName -ErrorAction Stop
    }
    if ($task.Principal.RunLevel -ne 'Highest') { throw 'T3 Code service task elevation could not be verified.' }
    if ($changed -and $task.State -eq 'Running') { Stop-ScheduledTask -InputObject $task -ErrorAction Stop }
    if ($changed -or $task.State -ne 'Running') {
        Start-ScheduledTask -InputObject $task -ErrorAction Stop
    }
}

function Wait-T3ServiceRunning([string]$homePath) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        Assert-StepContinues
        $task = Get-T3ServiceTask
        if (!$task -or !(Test-T3TaskHome $task $homePath)) {
            throw 'The T3 Code service registration changed while waiting for it to start.'
        }
        if ($task.State -eq 'Running') { return $task }
        if ($task.State -eq 'Disabled') { break }
        Start-Sleep -Milliseconds 250
    } while ($clock.Elapsed.TotalSeconds -lt 6)
    throw 'The T3 Code service did not reach Running. Check its status in T3 Code before retrying.'
}

function Test-T3LanFirewallRule($rule, [string]$program) {
    if (!$rule -or $rule.Enabled -ne 'True' -or $rule.Direction -ne 'Inbound' -or
        $rule.Action -ne 'Allow' -or $rule.Profile -ne 'Any') { return $false }
    $application = $rule | Get-NetFirewallApplicationFilter
    $port = $rule | Get-NetFirewallPortFilter
    $address = $rule | Get-NetFirewallAddressFilter
    return ($application.Program -eq $program -and $port.Protocol -eq 'TCP' -and
        $port.LocalPort -eq 'Any' -and $port.RemotePort -eq 'Any' -and
        @($address.RemoteAddress).Count -eq 1 -and $address.RemoteAddress -eq 'LocalSubnet')
}

function Sync-T3LanFirewallRule($task, [switch]$WriteRule) {
    $program = Get-T3TaskProgram $task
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
        LocalPort = 'Any'
        RemotePort = 'Any'
        Program = $program
        RemoteAddress = 'LocalSubnet'
    }
    $current = Get-NetFirewallRule -Name $rule.Name -ErrorAction SilentlyContinue
    if (Test-T3LanFirewallRule $current $program) { return $true }
    if (!$WriteRule) {
        $filters = Get-NetFirewallApplicationFilter -Program $program -ErrorAction SilentlyContinue
        foreach ($filter in $filters) {
            $existing = Get-NetFirewallRule -AssociatedNetFirewallApplicationFilter $filter
            if (Test-T3LanFirewallRule $existing $program) { return $true }
        }
        return $false
    }
    if ($current) {
        Set-NetFirewallRule @rule -ErrorAction Stop | Out-Null
    } else {
        New-NetFirewallRule @rule -DisplayName 'nav-win T3 Code local network' -ErrorAction Stop | Out-Null
    }
    return $true
}

function Get-T3AccessStatus([string]$cli) {
    $status = (Invoke-InstallCommand $cli @('status', '--json') 15) -join [Environment]::NewLine | ConvertFrom-Json
    if ($status.service.installed -isnot [bool] -or $status.lan.enabled -isnot [bool]) {
        throw 'T3 Code returned an incomplete service status.'
    }
    return $status
}

function Invoke-T3ServiceConfiguration([string]$cli, [string]$homePath, [string]$ExpectedVersion, [switch]$Preview) {
    $task = Get-T3ServiceTask
    if ($task -and !(Test-T3TaskHome $task $homePath)) {
        Write-StepDetail "The existing T3 Code task does not match the current Windows user and T3 home ($homePath). Review it before retrying."
        return 'Action'
    }
    if ($task.State -eq 'Disabled' -or $task.Settings.Enabled -eq $false) {
        Write-StepDetail 'The existing T3 Code task is disabled. Review it in Task Scheduler before retrying.'
        return 'Action'
    }
    if ($task -and $cli -ne (Get-T3TaskProgram $task)) {
        Write-StepDetail 'The T3 Code service runtime changed during setup. Review the existing service before retrying.'
        return 'Action'
    }
    if (!$Preview -and (Get-T3CommandVersion $cli) -cne $ExpectedVersion) {
        Write-StepDetail "The T3 Code runtime changed during setup. Verify v$ExpectedVersion is available and retry."
        return 'Action'
    }
    $status = if ($cli) { Get-T3AccessStatus $cli }
    if ($status.service.supported -eq $false) {
        Write-StepDetail 'T3 Code reports that background service setup is unavailable.'
        return 'Action'
    }
    if ($status.service.otherBaseDir -or ($task -and !$status.service.installed) -or
        (!$task -and $status.service.installed)) {
        Write-StepDetail 'T3 Code and Windows report different service registrations. Review the existing service before retrying.'
        return 'Action'
    }
    if ($status.service.installedVersion -and $status.service.installedVersion -cne $ExpectedVersion) {
        Write-StepDetail "T3 Code reports a v$($status.service.installedVersion) service. Align it with t3 v$ExpectedVersion before retrying."
        return 'Action'
    }
    if ($task) {
        $runningConflict = Find-T3RunningServiceConflict $homePath $cli
        if ($runningConflict) {
            Write-StepDetail "T3 Code is still running from $runningConflict. Run t3 service restart under the same Windows account to load the registered v$ExpectedVersion runtime, then retry."
            return 'Action'
        }
    }
    $file = Join-Path $homePath 'service.env'
    $settings = if (Test-Path -LiteralPath $file -PathType Leaf) { [IO.File]::ReadAllText($file) } else { '' }
    if ($status.lan.hostOverride -or $env:T3CODE_HOST -or
        $settings -match '(?m)^[ \t]*(?:export[ \t]+)?T3CODE_HOST[ \t]*=') {
        Write-StepDetail 'T3 Code has a custom T3CODE_HOST binding. Review it before enabling LAN access.'
        return 'Action'
    }
    $desktopFile = Join-Path $homePath 'userdata\desktop-settings.json'
    $desktopSettings = if (Test-Path -LiteralPath $desktopFile -PathType Leaf) {
        [IO.File]::ReadAllText($desktopFile) | ConvertFrom-Json
    } else { [pscustomobject]@{} }
    if ($desktopSettings -isnot [pscustomobject]) { throw 'T3 Code desktop settings must contain a JSON object.' }
    $needsUp = !$status.service.installed -or !$status.lan.enabled
    $needsStart = $task -and $task.State -ne 'Running'
    $needsElevation = $task -and $task.Principal.RunLevel -ne 'Highest'
    $needsFirewall = !$task -or !(Sync-T3LanFirewallRule $task)
    $needsDesktop = $desktopSettings.localEnvironmentEnabled -isnot [bool] -or $desktopSettings.localEnvironmentEnabled
    if (!$needsUp -and !$needsStart -and !$needsElevation -and !$needsFirewall -and !$needsDesktop) {
        Write-StepDetail 'The existing T3 Code service and LAN access are ready.'
        return 'Ready'
    }
    if ($needsUp) { Write-StepDetail 'Enable the T3 Code background service and LAN access.' }
    elseif ($needsStart) { Write-StepDetail 'Start the existing T3 Code background service.' }
    if ($needsElevation) { Write-StepDetail 'Set the existing T3 Code task to run with highest privileges.' }
    if ($needsFirewall) { Write-StepDetail 'Allow the T3 Code service through Windows Firewall from the local subnet.' }
    if ($needsDesktop) { Write-StepDetail 'Set the desktop client to use the T3 Code service.' }
    if ($Preview) { return 'Planned' }

    Write-StepProgress 'Configuring'
    if ($needsUp) {
        Invoke-InstallCommand $cli @('up', '--lan', '--yes') 120 -LiveOutput | Out-Null
        $status = Get-T3AccessStatus $cli
        $configuredTask = Get-T3ServiceTask
        if (!$status.service.installed -or $status.service.otherBaseDir -or !$status.lan.enabled -or
            $status.lan.hostOverride -or !$configuredTask -or !(Test-T3TaskHome $configuredTask $homePath)) {
            throw 'T3 Code did not confirm an installed service with LAN access enabled.'
        }
        if ($cli -ne (Get-T3TaskProgram $configuredTask) -or
            ($status.service.installedVersion -and $status.service.installedVersion -cne $ExpectedVersion)) {
            throw "T3 Code did not register the verified v$ExpectedVersion runtime for the service."
        }
    }
    $task = Get-T3ServiceTask
    if (!$task -or !(Test-T3TaskHome $task $homePath) -or $task.State -eq 'Disabled' -or
        $task.Settings.Enabled -eq $false -or $cli -ne (Get-T3TaskProgram $task)) {
        throw 'The T3 Code service registration changed before it could be configured.'
    }
    Initialize-T3ServiceTask $task
    $task = Wait-T3ServiceRunning $homePath
    if ($task.Principal.RunLevel -ne 'Highest') { throw 'T3 Code service task elevation could not be verified.' }
    if ($cli -ne (Get-T3TaskProgram $task) -or (Get-T3CommandVersion $cli) -cne $ExpectedVersion -or
        (Find-T3RunningServiceConflict $homePath $cli)) {
        throw "The running T3 Code task does not match the verified v$ExpectedVersion runtime."
    }
    if (!(Sync-T3LanFirewallRule $task)) {
        $null = Sync-T3LanFirewallRule $task -WriteRule
        if (!(Sync-T3LanFirewallRule $task)) { throw 'The local-subnet firewall rule could not be verified.' }
    }
    if ($needsDesktop) {
        $desktopSettings | Add-Member -NotePropertyName localEnvironmentEnabled -NotePropertyValue $false -Force
        Write-T3SettingsFile $desktopFile ($desktopSettings | ConvertTo-Json -Depth 100)
    }
    Write-StepDetail 'Verified LAN access and the local-subnet firewall rule.'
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
    Assert-StepContinues
    Write-StepDetail "PowerShell: Enable-WindowsOptionalFeature -Online -FeatureName '$name' -All -NoRestart"
    $enabled = Enable-WindowsOptionalFeature -Online -FeatureName $name -All -NoRestart -WarningAction SilentlyContinue
    Save-AppInstallReceipt 'sandbox' -PendingRestart:($enabled.RestartNeeded)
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

function Get-UacSettings {
    Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
}

function Test-UacNeverNotify($settings) {
    return ($settings.ConsentPromptBehaviorAdmin -eq 0 -and $settings.PromptOnSecureDesktop -eq 0)
}

function Set-RecipeUac {
    $current = Get-UacSettings
    Write-StepDetail "Current administrator prompt: $($current.ConsentPromptBehaviorAdmin). Proposed: Never notify."
    if (Test-UacNeverNotify $current) { return 'Ready' }
    if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
        Write-StepDetail 'Review UAC with the organization that manages this domain-joined PC.'
        return 'Action'
    }
    if (!$Apply) { return 'Planned' }
    Set-ItemProperty -LiteralPath $current.PSPath -Name ConsentPromptBehaviorAdmin -Value 0 -Type DWord
    Set-ItemProperty -LiteralPath $current.PSPath -Name PromptOnSecureDesktop -Value 0 -Type DWord
    return 'Ready'
}

function Get-ManagedExecutionPolicy($policies) {
    $policies | Where-Object { $_.Scope -in 'MachinePolicy', 'UserPolicy' -and $_.ExecutionPolicy -ne 'Undefined' } |
        Select-Object -First 1
}

function Format-ExecutionPolicyStatus($policies) {
    $machine = ($policies | Where-Object Scope -EQ 'LocalMachine').ExecutionPolicy
    $user = ($policies | Where-Object Scope -EQ 'CurrentUser').ExecutionPolicy
    $managed = Get-ManagedExecutionPolicy $policies
    $machineLabel = if ($machine -eq 'Undefined') { 'Not configured' } else { $machine }
    # Ignore the temporary Process policy inherited by nav-win's runner.
    $effective = if ($managed) { "$($managed.ExecutionPolicy) (Group Policy)" }
        elseif ($user -ne 'Undefined') { "$user (current-user override)" }
        elseif ($machine -ne 'Undefined') { $machine }
        else { 'Restricted (Windows default)' }
    return "Machine default: $machineLabel. Effective for this user: $effective."
}

function Set-RecipeExecutionPolicy {
    $policies = Get-ExecutionPolicy -List
    $current = ($policies | Where-Object Scope -EQ 'LocalMachine').ExecutionPolicy
    Write-StepDetail (Format-ExecutionPolicyStatus $policies)
    if ($current -eq 'Bypass') {
        Write-StepDetail 'The machine default is already set to Bypass.'
        return 'Ready'
    }
    $managed = Get-ManagedExecutionPolicy $policies
    if ($managed -and $managed.ExecutionPolicy -ne 'Bypass') {
        Write-StepDetail 'Group Policy controls script execution. Review it with your administrator.'
        return 'Action'
    }
    if ($ResumingPreferences -and !$preferences.MachinePowerShellPolicyApproved) {
        Write-StepDetail 'This saved plan predates machine-wide PowerShell setup. Review the setting and click Apply and verify.'
        return 'Action'
    }
    if (!$Apply) {
        Write-StepDetail 'Proposed machine default: Bypass for Windows PowerShell.'
        return 'Planned'
    }
    try {
        Set-ExecutionPolicy -Scope LocalMachine -ExecutionPolicy Bypass -Force -ErrorAction Stop
    } catch {
        # A higher-priority scope, including the runner's Process policy, can mask the write.
        if ($_.FullyQualifiedErrorId -notmatch '^ExecutionPolicyOverride(?:,|$)') { throw }
    }
    $policies = Get-ExecutionPolicy -List
    if (($policies | Where-Object Scope -EQ 'LocalMachine').ExecutionPolicy -ne 'Bypass') {
        throw 'The machine execution policy did not change.'
    }
    Write-StepDetail (Format-ExecutionPolicyStatus $policies)
    return 'Ready'
}
