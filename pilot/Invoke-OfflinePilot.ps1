#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$BundlePath,
    [switch]$Apply,
    [switch]$SmokeTest,
    [switch]$PreviewJson,
    [switch]$ResultJson,
    [switch]$Verify,
    [switch]$InventoryJson,
    [ValidatePattern('^(None|[A-Za-z0-9]+(,[A-Za-z0-9]+)*)$')]
    [string]$Selected = 'None',
    [switch]$ReadPreferences,
    [switch]$ResumingPreferences,
    [ValidatePattern('^nav-win-[0-9a-f]{32}$')]
    [string]$ControlPipe
)

$ErrorActionPreference = 'Stop'
$packages = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'packages.json') -Raw | ConvertFrom-Json
if (!$BundlePath) { $BundlePath = Join-Path $PSScriptRoot '..\pilot-x64' }
$bundle = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BundlePath)
$wslRegistrationKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
$stateKey = 'HKCU:\Software\nav-win\OfflinePilot'
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')
$windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -or [int]$windows.CurrentBuild -lt 26100 -or
    $windows.EditionID -notin 'Professional', 'Enterprise') {
    throw "nav-win requires x64 Windows 11 24H2 or later, Pro or Enterprise. Detected $($windows.EditionID) $($windows.DisplayVersion) (build $($windows.CurrentBuild))."
}
if ($SmokeTest -and !$Apply) {
    throw 'Use -Apply with -SmokeTest to allow the local test image to be loaded and run.'
}
if ($PreviewJson -and $Apply) {
    throw '-PreviewJson is only available for read-only previews.'
}
if ($Verify -and !$Apply) { throw '-Verify requires -Apply.' }
if ($ControlPipe -and !($Apply -and $ResultJson -and $ReadPreferences)) {
    throw '-ControlPipe requires -Apply, -ResultJson and -ReadPreferences.'
}
$InteractiveControl = [bool]$ControlPipe

$structured = $PreviewJson -or $ResultJson
$selection = $Selected.Split(',')
foreach ($id in $selection) {
    if ($id -ne 'None' -and !$packages.PSObject.Properties[$id].Value.name) { throw "Unknown component: $id" }
    if ($id -eq 'None' -and $selection.Count -gt 1) { throw 'None must be selected by itself.' }
}
. (Join-Path $PSScriptRoot 'InstallRun.ps1')
$preferences = if ($ReadPreferences) {
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::ReadLine())) | ConvertFrom-Json
}
if ($InteractiveControl) {
    # Native commands inherit stdin. Keep pending control reads on a separate pipe.
    $connection = [IO.Pipes.NamedPipeClientStream]::new('.', $ControlPipe, [IO.Pipes.PipeDirection]::In,
        [IO.Pipes.PipeOptions]::Asynchronous)
    $connection.Connect(5000)
    $controlReader = [IO.StreamReader]::new($connection, [Text.Encoding]::UTF8)
    $script:controlRead = $controlReader.ReadLineAsync()
}
. (Join-Path $PSScriptRoot 'RecipeConfiguration.ps1')
$configuration = Get-RecipeActions
if ($SmokeTest -and 'Docker' -notin $selection) { throw '-SmokeTest requires Docker in the selection.' }
$stepDetailsByName = @{}
if ($structured) { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) }

$receiptKey = Join-Path $stateKey 'Installations'

function Get-InstalledFileIdentity([string]$path) {
    if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
        $file = Get-Item -LiteralPath $path
        return "$($file.FullName)|$($file.Length)|$($file.CreationTimeUtc.Ticks)|$($file.LastWriteTimeUtc.Ticks)"
    }
}

function Get-InstalledAppIdentity([string]$id) {
    switch ($id) {
        'git' { return Get-InstalledFileIdentity (Find-GitExecutable) }
        'postgresql' {
            return ((Get-PostgreSqlRoots | ForEach-Object {
                "$_|$(Get-InstalledFileIdentity (Join-Path $_ 'bin\postgres.exe'))"
            }) -join ';')
        }
        'wsl' {
            $file = Get-InstalledFileIdentity (Join-Path $env:ProgramFiles 'WSL\wsl.exe')
            if ($file) { return $file }
            return (Get-AppxPackage -Name MicrosoftCorporationII.WindowsSubsystemForLinux).PackageFullName
        }
        'ubuntu' { return (Find-UbuntuRegistration).Distro.PSChildName }
        'docker' { return ((Get-DockerDesktop | ForEach-Object { Get-InstalledFileIdentity $_ }) -join ';') }
        'greenshot' { return Get-InstalledFileIdentity (Find-GreenshotExecutable) }
        'sandbox' {
            $state = (Get-WindowsOptionalFeature -Online -FeatureName Containers-DisposableClientVM -WarningAction SilentlyContinue).State.ToString()
            if ($state -in 'Enabled', 'EnablePending') { return 'Windows Sandbox enabled' }
            return
        }
        'codex' {
            $codex = Get-InstalledFileIdentity (Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin\codex.exe')
            if ($codex) { return $codex }
            return Get-InstalledFileIdentity (Find-ExistingCli @('codex.exe', 'codex.cmd'))
        }
        'opencode' {
            $opencode = Find-ExistingCli @('opencode.exe', 'opencode.cmd')
            if (!$opencode) { $opencode = Join-Path $env:APPDATA 'npm\opencode.cmd' }
            return Get-InstalledFileIdentity $opencode
        }
        'python' { return (Find-ExistingPython (Find-PythonRuntime)).Identity }
        default {
            $registration = Get-RegisteredPackage $packages.$id
            if ($registration) {
                return "$($registration.PSPath)|$($registration.DisplayVersion)|$($registration.InstallDate)|$($registration.InstallLocation)"
            }
        }
    }
}

function Save-AppInstallReceipt([string]$id, [string]$identity, [switch]$PendingRestart) {
    if ($PendingRestart) { $identity = "PendingRestart|$boot" }
    elseif (!$identity) { $identity = Get-InstalledAppIdentity $id }
    if (!$identity) { return }
    if (!(Test-Path -LiteralPath $receiptKey)) { New-Item -Path $receiptKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $receiptKey -Name $id -Value $identity -PropertyType String -Force | Out-Null
}

function Complete-AppInstallReceipts {
    $receipts = Get-ItemProperty -LiteralPath $receiptKey -ErrorAction SilentlyContinue
    foreach ($entry in $receipts.PSObject.Properties | Where-Object {
        $packages.PSObject.Properties[$_.Name].Value.name -and $_.Value -like 'PendingRestart|*'
    }) {
        if ($entry.Value -eq "PendingRestart|$boot") { continue }
        try { $identity = Get-InstalledAppIdentity $entry.Name } catch { continue }
        if ($identity) { Save-AppInstallReceipt $entry.Name $identity }
        else { Remove-ItemProperty -LiteralPath $receiptKey -Name $entry.Name }
    }
}

function Get-AppInventory {
    $env:Path += ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $receipts = Get-ItemProperty -LiteralPath $receiptKey -ErrorAction SilentlyContinue
    foreach ($entry in $packages.PSObject.Properties | Where-Object { $_.Value.name }) {
        $id = $entry.Name
        $osVersion = $null
        try {
            $unverified = $false
            $identity = if ($id -eq 'ubuntu') {
                $ubuntu = Find-UbuntuRegistration
                $osVersion = $ubuntu.Distro.OsVersion
                $unverified = $ubuntu.Unverified.Count -gt 0
                $ubuntu.Distro.PSChildName
            } elseif ($id -eq 'python') {
                $python = Find-ExistingPython (Find-PythonRuntime)
                $osVersion = $python.Version
                $python.Identity
            } else { Get-InstalledAppIdentity $id }
            $receipt = $receipts.$id
            $status = if ($receipt -eq "PendingRestart|$boot") { 'PendingRestart' }
                elseif (!$identity -and $unverified) { 'Unknown' }
                elseif (!$identity) { 'Absent' }
                elseif ($receipt -like 'PendingRestart|*') { 'PendingVerification' }
                elseif ($identity -eq $receipt) { 'NavWin' }
                else { 'Existing' }
        } catch { $status = 'Unknown' }
        [pscustomobject]@{ Id = $id; Status = $status; Version = $osVersion }
    }
}

function Write-StepDetail([string]$message) {
    if ($structured) { $stepDetails.Add($message) }
    else { Write-Host $message }
    if ($ResultJson) {
        foreach ($line in $message -split '\r\n|\n|\r') { Write-StepProgress 'Detail' $stepName $line }
    }
}

function Write-StepOutput {
    process {
        Write-StepDetail ([string]$_)
    }
}

function Write-StepProgress([string]$status, [string]$name = $stepName, [string]$detail) {
    if ($ResultJson) { [Console]::Error.WriteLine("NAVWIN_PROGRESS $status`t$name`t$detail") }
}

function Set-SkippedStep([string]$name, [string]$detail, [string]$status = 'Blocked') {
    if (!(Wait-InstallBoundary)) { return 'Queued' }
    $stepDetailsByName[$name] = @($detail)
    Write-StepProgress 'Detail' $name $detail
    Write-StepProgress $status $name
    return $status
}

function Get-VerifiedPayload($package) {
    $path = Join-Path $bundle $package.file
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("Missing payload: $path. Reconnect the bundle and click Apply and verify.")
    }
    if ($Apply) { Write-StepDetail "Verifying $($package.file)." }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $package.sha256) {
        throw "SHA-256 mismatch: $path"
    }
    Assert-StepContinues
    return $path
}

function Get-FileVersion([string]$path) {
    $version = (Get-Item -LiteralPath $path).VersionInfo.ProductVersion
    if ($version -notmatch '^\d+\.\d+\.\d+(?:\.\d+)?') {
        throw "Could not read the installed version of $path."
    }
    return [version]$Matches[0]
}

function Get-ExitCode([string]$file, [string[]]$arguments, [switch]$WaitForInstallerOnly) {
    Assert-StepContinues
    $quotedFile = "'" + $file.Replace("'", "''") + "'"
    $quotedArguments = ($arguments | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', '
    $command = "Start-Process -FilePath $quotedFile -ArgumentList @($quotedArguments) -PassThru"
    if (!$WaitForInstallerOnly) { $command += ' -Wait' }
    Write-StepDetail "PowerShell: $command"
    if ($InteractiveControl -and !$WaitForInstallerOnly) {
        # Keep Start-Process -Wait's process-tree behavior while the runner polls the wizard.
        $shellCommand = '$ErrorActionPreference = "Stop"; $installer = ' + $command + '; exit $installer.ExitCode'
        $code = (Invoke-InstallShell $shellCommand 0 -LiveOutput).ExitCode
    } else {
        $process = Start-Process -FilePath $file -ArgumentList $arguments -Wait:(!$WaitForInstallerOnly) -PassThru
        try { $code = Wait-InstallProcess $process 0 }
        finally { $process.Dispose() }
    }
    Write-StepDetail "$(Split-Path -Leaf $file) returned exit code $code."
    if ($code -notin 0, 3010) {
        throw "$(Split-Path -Leaf $file) returned exit code $code."
    }
    return $code
}

function Set-RebootMarker([string]$name) {
    if (!(Test-Path -LiteralPath $stateKey)) {
        New-Item -Path $stateKey -Force | Out-Null
    }
    New-ItemProperty -Path $stateKey -Name $name -Value $boot -PropertyType String -Force | Out-Null
}

function Get-WslVersion {
    $wslPath = Join-Path $env:ProgramFiles 'WSL\wsl.exe'
    if (Test-Path -LiteralPath $wslPath -PathType Leaf) {
        return Get-FileVersion $wslPath
    }
    $store = @(Get-AppxPackage -Name MicrosoftCorporationII.WindowsSubsystemForLinux)
    if ($store.Count -gt 1) { throw 'Multiple WSL packages detected. Review the installed packages.' }
    if ($store.Count -eq 1) { return [version]$store[0].Version }
}

function Invoke-WslStep {
    $feature = (Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform).State.ToString()
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).RebootBoot }
    if ($feature -eq 'EnablePending' -or $marker -eq $boot) {
        Write-StepDetail 'Windows must restart before provisioning can continue.'
        return 'Restart'
    }
    if ($feature -notin 'Enabled', 'Disabled') {
        throw "Virtual Machine Platform is in state $feature. Review Windows Features before retrying."
    }
    if ($Apply -and $marker) { Remove-ItemProperty -Path $stateKey -Name RebootBoot }

    $version = Get-WslVersion
    if ($version) {
        Write-StepDetail "Detected WSL $version."
        if ($version -lt [version]$packages.wsl.minimumVersion) {
            throw "WSL $version needs a separately approved upgrade to at least $($packages.wsl.minimumVersion)."
        }
        if ($version -lt [version]$packages.wsl.version) {
            Write-StepDetail "Reusing compatible WSL $version. The bundle contains $($packages.wsl.version) for a future upgrade test."
        }
    }
    if ($version -and $feature -eq 'Enabled') { return 'Ready' }

    if (!$version) { $installer = Get-VerifiedPayload $packages.wsl }
    if (!$Apply) {
        Write-StepDetail 'Plan: prepare WSL from local files as needed, then restart Windows.'
        return 'Planned'
    }

    $code = 0
    if (!$version) {
        Write-StepProgress 'Installing'
        $msi = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        $code = Get-ExitCode $msi @('/i', ('"{0}"' -f $installer), '/qn', '/norestart')
        Save-AppInstallReceipt 'wsl' -PendingRestart:($code -eq 3010)
    }
    if ($code -eq 3010) { Set-RebootMarker 'RebootBoot' }
    if ($feature -eq 'Disabled') {
        if (Test-SkipRequested) {
            # Keep the installer's restart request even if feature setup was skipped.
            if ($code -ne 3010) { Assert-StepContinues }
            Write-StepDetail 'Windows must restart to finish the WSL installer. Virtual Machine Platform setup was skipped.'
            return 'Restart'
        }
        Write-StepProgress 'Configuring'
        Write-StepDetail 'PowerShell: Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -All -NoRestart'
        Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -All -NoRestart -WarningAction SilentlyContinue | Out-Null
    }
    Set-RebootMarker 'RebootBoot'
    Write-StepDetail 'Restart Windows, sign in as the same user, and reopen nav-win.'
    return 'Restart'
}

function Invoke-WslDetectionCommand([string[]]$arguments) {
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    $command = Format-InstallCommand $wsl $arguments
    try {
        $probe = Invoke-InstallShell ('$env:WSL_UTF8 = "1"; ' + $command + '; exit $LASTEXITCODE') 6 -QuietErrors
        if ($probe.ExitCode -eq 0) {
            return @($probe.Output | ForEach-Object { $_.Replace([string][char]0, '').Trim() } | Where-Object { $_ })
        }
    } catch [OperationCanceledException] { throw }
    catch { }
}

function Get-WslRegistrations {
    if (Test-Path -LiteralPath $wslRegistrationKey) {
        Get-ChildItem -LiteralPath $wslRegistrationKey | Get-ItemProperty | Where-Object DistributionName
    }
}

function Find-UbuntuRegistration([switch]$ProbeStopped) {
    $ubuntuDistros = [Collections.Generic.List[object]]::new()
    $unknown = [Collections.Generic.List[object]]::new()
    $result = [pscustomobject]@{ Distro = $null; Unverified = @() }
    $registrations = @(Get-WslRegistrations)
    if (!$registrations.Count) { return $result }

    $default = (Get-ItemProperty -LiteralPath $wslRegistrationKey).DefaultDistribution
    foreach ($distro in $registrations) {
        if ($distro.Flavor -eq 'ubuntu' -or (!$distro.Flavor -and (
            $distro.PackageFamilyName -match '^CanonicalGroupLimited\.Ubuntu(?:[0-9][0-9.]*)?(?:onWindows|LTS)?_79rhkp1fndgsc$' -or
            $distro.DistributionName -match '^Ubuntu(?:-\d{2}\.\d{2}(?:\.\d+)?|-Preview)?$'))) {
            $ubuntuDistros.Add($distro)
        } elseif (!$distro.Flavor -and $distro.DistributionName -notin 'docker-desktop', 'docker-desktop-data') {
            $unknown.Add($distro)
        }
    }

    $candidates = @($unknown | Sort-Object @{ Expression = { $_.PSChildName -ne $default } }, DistributionName)
    if ($candidates.Count -and !($ubuntuDistros | Where-Object PSChildName -EQ $default)) {
        $running = @(Invoke-WslDetectionCommand @('--list', '--running', '--quiet'))
        foreach ($candidate in $candidates) {
            if ($ubuntuDistros.Count -and $candidate.PSChildName -ne $default) { break }
            if ($candidate.DistributionName -notin $running -and !$ProbeStopped) { continue }
            $release = @(Invoke-WslDetectionCommand @('--distribution', $candidate.DistributionName,
                '--user', 'root', '--exec', '/bin/cat', '/etc/os-release'))
            $id = $release | Where-Object { $_ -match '^ID=' } | Select-Object -First 1
            if (!$id) { continue }
            $flavor = [regex]::Match([string]$id, '^ID=["'']?([a-zA-Z0-9._-]+)["'']?$')
            if (!$flavor.Success) { continue }
            $null = $unknown.Remove($candidate)
            if ($flavor.Groups[1].Value -eq 'ubuntu') {
                $version = $release | Where-Object { $_ -match '^VERSION_ID=' } | Select-Object -First 1
                if ($version -match '^VERSION_ID=["'']?([0-9.]+)["'']?$') {
                    Add-Member -InputObject $candidate -NotePropertyName OsVersion -NotePropertyValue $Matches[1] -Force
                }
                $ubuntuDistros.Add($candidate)
            }
        }
    }
    $result.Distro = $ubuntuDistros | Sort-Object @{ Expression = { $_.PSChildName -ne $default } },
        @{ Expression = { $_.DistributionName -ne $packages.ubuntu.distribution } }, DistributionName |
        Select-Object -First 1
    $result.Unverified = @($unknown | ForEach-Object DistributionName)
    return $result
}

function Invoke-UbuntuStep {
    $name = $packages.ubuntu.distribution
    $detected = Find-UbuntuRegistration -ProbeStopped:$Apply
    $distro = $detected.Distro
    if (!$distro) {
        if ($detected.Unverified.Count) {
            Write-StepDetail "Could not identify these WSL distributions: $($detected.Unverified -join ', ')."
            if (!$Apply) {
                Write-StepDetail 'Apply will check them before installing Ubuntu.'
                return 'Planned'
            }
            Write-StepDetail 'Ubuntu was not installed. Make those distributions available, then retry.'
            return 'Failed'
        }
        $path = Get-VerifiedPayload $packages.ubuntu
        if (!$Apply) { Write-StepDetail "Plan: install $name from the local image."; return 'Planned' }
        $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
        Write-StepProgress 'Installing'
        Invoke-InstallCommand $wsl @('--install', '--from-file', $path, '--no-launch') -LiveOutput
        $installed = @(Get-WslRegistrations | Where-Object DistributionName -EQ $name)
        if ($installed.Count -ne 1 -or $installed[0].Version -ne 2) {
            throw "Expected $name to register using WSL 2."
        }
        $distro = $installed[0]
        Save-AppInstallReceipt 'ubuntu' $distro.PSChildName
    } else {
        $version = if ($distro.OsVersion) { " (Ubuntu $($distro.OsVersion))" }
        Write-StepDetail "Reusing $($distro.DistributionName)$version for the current Windows user."
    }
    $script:ubuntuRegistration = $distro
    return 'Ready'
}

function Get-DockerDesktop {
    @(
        (Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\Docker Desktop.exe')
        (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
}

function Invoke-GitStep {
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).GitRebootBoot }
    if ($marker -eq $boot) {
        Write-StepDetail 'Git setup is staged and will finish after Windows restarts.'
        return 'Restart'
    }
    if ($Apply -and $marker) { Remove-ItemProperty -LiteralPath $stateKey -Name GitRebootBoot }
    if (Find-GitExecutable) { return Invoke-GitVerification }

    $installer = Get-VerifiedPayload $packages.git
    Write-StepDetail "Git for Windows $($packages.git.version) ($($packages.git.architecture), all users) from the local bundle."
    if (!$Apply) { return 'Planned' }
    Write-StepProgress 'Installing'
    $code = Get-ExitCode $installer $packages.git.arguments
    Save-AppInstallReceipt 'git' -PendingRestart:($code -eq 3010)
    if ($code -eq 3010) {
        Set-RebootMarker 'GitRebootBoot'
        Write-StepDetail 'Git setup is staged and will finish after Windows restarts.'
        return 'Restart'
    }
    if (!(Find-GitExecutable)) { throw 'Git setup finished but git.exe was not found.' }
    return 'Ready'
}

function Invoke-GitVerification {
    $git = Find-GitExecutable
    if (!$git) { throw 'Git could not be found after setup.' }
    $version = Invoke-InstallCommand $git @('--version') 15
    if ($version -notmatch '^git version \d+\.\d+') { throw 'Git did not report a recognizable version.' }
    Write-StepDetail "$version at $git"
    return 'Ready'
}

function Get-PostgreSqlRoots {
    Get-ChildItem 'HKLM:\SOFTWARE\PostgreSQL\Installations' -ErrorAction SilentlyContinue |
        Get-ItemProperty | ForEach-Object { $_.'Base Directory' } |
        Where-Object { $_ } | Sort-Object -Unique
}

function Get-PostgreSqlBin {
    $roots = @(Get-PostgreSqlRoots)
    if ($roots.Count -gt 1) {
        throw 'Multiple PostgreSQL installations were found. Review which installation should be on PATH.'
    }
    if ($roots.Count -eq 0) { return }

    $folder = Join-Path $roots[0] 'bin'
    if ($folder.Contains(';') -or !(Test-Path -LiteralPath (Join-Path $folder 'psql.exe') -PathType Leaf) -or
        !(Test-Path -LiteralPath (Join-Path $folder 'postgres.exe') -PathType Leaf)) {
        throw 'The registered PostgreSQL installation is missing its server or command-line tools, or its bin path is invalid. Review the installation before retrying.'
    }
    return $folder
}

function Add-RecipeUserPath([string]$folder) {
    if ($folder.Contains(';')) { throw 'The command directory cannot be added to PATH because it contains a semicolon.' }
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $Apply)
    if (!$key -and $Apply) { $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment') }
    try {
        $old = if ($key) { [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } else { '' }
        $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $items = ($machine + ';' + $old).Split(';') | ForEach-Object {
            [Environment]::ExpandEnvironmentVariables($_).Trim().Trim('"').TrimEnd('\')
        }
        if ($folder.TrimEnd('\') -in $items) {
            Write-StepDetail "Already on PATH: $folder"
            return 'Ready'
        }
        Write-StepDetail "Append to user PATH: $folder"
        if (!$Apply) { return 'Planned' }

        Write-StepProgress 'Configuring'
        $new = @($old.TrimEnd(';'), $folder) | Where-Object { $_ }
        $kind = if ($key.GetValueNames() -contains 'Path') { $key.GetValueKind('Path') }
            else { [Microsoft.Win32.RegistryValueKind]::ExpandString }
        $key.SetValue('Path', ($new -join ';'), $kind)
        Write-StepDetail 'Sign out and sign back in to refresh PATH in new apps.'
        return 'Ready'
    } finally { if ($key) { $key.Dispose() } }
}

function Invoke-PostgreSqlStep {
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).PostgreSqlRebootBoot }
    if ($marker -eq $boot) {
        Write-StepDetail 'PostgreSQL setup will finish after Windows restarts.'
        return 'Restart'
    }
    if ($Apply -and $marker) { Remove-ItemProperty -LiteralPath $stateKey -Name PostgreSqlRebootBoot }

    $folder = Get-PostgreSqlBin
    if (!$folder) {
        $installer = Get-VerifiedPayload $packages.postgresql
        Write-StepDetail "Install PostgreSQL $($packages.postgresql.version) from the offline bundle, then add its bin directory to user PATH."
        Write-StepDetail 'Set the database password in the PostgreSQL setup window and keep Command Line Tools selected.'
        if (!$Apply) { return 'Planned' }
        Write-StepProgress 'Installing'
        $code = Get-ExitCode $installer $packages.postgresql.arguments
        Save-AppInstallReceipt 'postgresql' -PendingRestart:($code -eq 3010)
        if ($code -eq 3010) {
            Set-RebootMarker 'PostgreSqlRebootBoot'
            Write-StepDetail 'PostgreSQL setup will finish after Windows restarts.'
            return 'Restart'
        }
        $folder = Get-PostgreSqlBin
        if (!$folder) { throw 'PostgreSQL setup finished without registering an installation.' }
    }
    $version = Invoke-RecipeCommand (Join-Path $folder 'psql.exe') @('--version')
    if ($version -notmatch '^psql \(PostgreSQL\) \d+') { throw 'psql did not report a recognizable version.' }
    Write-StepDetail "$version at $folder"
    return Add-RecipeUserPath $folder
}

function Find-GreenshotExecutable {
    foreach ($root in 'HKCU:\SOFTWARE', 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node') {
        $entry = Get-ItemProperty "$root\Microsoft\Windows\CurrentVersion\Uninstall\Greenshot_is1" -ErrorAction SilentlyContinue
        if ($entry.InstallLocation) {
            $path = Join-Path $entry.InstallLocation 'Greenshot.exe'
            if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
        }
    }
    $paths = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Greenshot\Greenshot.exe')
        (Join-Path $env:ProgramFiles 'Greenshot\Greenshot.exe')
        (Join-Path ${env:ProgramFiles(x86)} 'Greenshot\Greenshot.exe')
    )
    return $paths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

function Invoke-GreenshotStep {
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).GreenshotRebootBoot }
    if ($marker -eq $boot) {
        Write-StepDetail 'Greenshot setup will finish after Windows restarts.'
        return 'Restart'
    }
    if ($Apply -and $marker) { Remove-ItemProperty -LiteralPath $stateKey -Name GreenshotRebootBoot }

    $executable = Find-GreenshotExecutable
    if (!$executable) {
        $installer = Get-VerifiedPayload $packages.greenshot
        Write-StepDetail "Install Greenshot $($packages.greenshot.version) silently, start it at Windows sign-in, and use Print Screen for region capture."
        if (!$Apply) { return 'Planned' }
        Write-StepProgress 'Installing'
        # Greenshot opens its website as a child process even during silent setup.
        $code = Get-ExitCode $installer $packages.greenshot.arguments -WaitForInstallerOnly
        Save-AppInstallReceipt 'greenshot' -PendingRestart:($code -eq 3010)
        if ($code -eq 3010) {
            Set-RebootMarker 'GreenshotRebootBoot'
            Write-StepDetail 'Greenshot setup will finish after Windows restarts.'
            return 'Restart'
        }
        $executable = Find-GreenshotExecutable
        if (!$executable) { throw 'Greenshot setup finished without installing Greenshot.exe.' }
        # /NORUN still launches Greenshot briefly to perform its setup work.
        $sessionId = (Get-Process -Id $PID).SessionId
        $setupProcesses = Get-Process -Name Greenshot -ErrorAction SilentlyContinue |
            Where-Object { $_.SessionId -eq $sessionId -and $_.Path -eq $executable }
        foreach ($process in $setupProcesses) { [void]$process.WaitForExit(15000) }
    }
    Write-StepDetail "Greenshot at $executable"
    if ($Apply) { Write-StepProgress 'Configuring' }
    return Set-GreenshotPreferences $executable
}

function Invoke-CodexStep {
    $bin = Join-Path $env:LOCALAPPDATA 'Programs\OpenAI\Codex\bin'
    $codex = Join-Path $bin 'codex.exe'
    $standalone = Test-Path -LiteralPath $codex -PathType Leaf
    $existing = if ($standalone) { $codex } else { Find-ExistingCli @('codex.exe', 'codex.cmd') }
    if ($existing) {
        Write-StepDetail "Detected Codex at $existing."
        if ($Apply) {
            try {
                Invoke-InstallCommand $existing @('--version') 15 | Write-StepOutput
            } catch [OperationCanceledException] { throw }
            catch {
                Write-StepDetail "Codex could not start. $($_.Exception.Message) Trying the standalone installer."
                $existing = $null
            }
        }
        if ($existing) {
            if ($standalone) { return Add-RecipeUserPath $bin }
            return 'Ready'
        }
    }

    Write-StepDetail 'Codex CLI requires internet access to install from OpenAI.'
    if (!$Apply) { return 'Planned' }
    Write-StepProgress 'Installing'
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $command = '$ErrorActionPreference = ''Stop''; $env:CODEX_NON_INTERACTIVE = ''1''; Invoke-RestMethod -TimeoutSec 30 https://chatgpt.com/codex/install.ps1 | Invoke-Expression'
    try {
        Invoke-InstallCommand $powershell @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $command) 120 -LiveOutput
    } catch [OperationCanceledException] { throw }
    catch {
        Write-StepDetail "Codex setup could not finish. $($_.Exception.Message) Confirm internet access to OpenAI and retry."
        return 'Action'
    }
    if (!(Test-Path -LiteralPath $codex -PathType Leaf)) {
        throw 'The OpenAI installer did not provide codex.exe in the standalone install directory.'
    }
    Invoke-InstallCommand $codex @('--version') 15 | Write-StepOutput
    Save-AppInstallReceipt 'codex'
    return Add-RecipeUserPath $bin
}

function Find-OpenCodeNpm {
    $command = Get-Command npm.cmd -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $path = Join-Path $env:ProgramFiles 'nodejs\npm.cmd'
    if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
}

function Find-ExistingCli([string[]]$names) {
    return (Get-Command -Name $names -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}

function Invoke-OpenCodeStep {
    $state = if (Test-Path -LiteralPath $stateKey) { Get-ItemProperty -LiteralPath $stateKey }
    if ($state.nodejsRebootBoot -eq $boot -or $state.OpenCodeNodeRebootBoot -eq $boot) {
        Write-StepDetail 'Restart Windows to finish Node.js setup before installing OpenCode.'
        return 'Restart'
    }
    if ($Apply -and $state.OpenCodeNodeRebootBoot) { Remove-ItemProperty -LiteralPath $stateKey -Name OpenCodeNodeRebootBoot }

    $npm = Find-OpenCodeNpm
    if ($npm) {
        try {
            $prefix = Invoke-InstallCommand $npm @('prefix', '--global') 15 |
                Where-Object { $_.Trim() } | Select-Object -Last 1
            if (!$prefix -or ![IO.Path]::IsPathRooted($prefix)) {
                throw 'npm did not report a global installation directory.'
            }
        } catch [OperationCanceledException] { throw }
        catch {
            $npmError = $_.Exception.Message
            $npm = $null
        }
    }
    if ($npm) {
        $opencode = Join-Path $prefix 'opencode.cmd'
        $package = Join-Path $prefix 'node_modules\@opencode\cli\package.json'
        $packagePresent = Test-Path -LiteralPath $package -PathType Leaf
        if ($packagePresent -and (Test-Path -LiteralPath $opencode -PathType Leaf)) {
            Write-StepDetail "Detected OpenCode at $opencode."
            if (!$Apply) { return Add-RecipeUserPath $prefix }
            try {
                $version = Invoke-InstallCommand $opencode @('--version') 15
                $version | Write-StepOutput
                return Add-RecipeUserPath $prefix
            } catch [OperationCanceledException] { throw }
            catch { Write-StepDetail "OpenCode could not start. $($_.Exception.Message)" }
        }
    }
    $existing = Find-ExistingCli @('opencode.exe', 'opencode.cmd')
    if ($existing -and $existing -ne $opencode) {
        Write-StepDetail "Detected OpenCode on PATH at $existing."
        if (!$Apply) { return 'Ready' }
        try {
            Invoke-InstallCommand $existing @('--version') 15 | Write-StepOutput
            return 'Ready'
        } catch [OperationCanceledException] { throw }
        catch { Write-StepDetail "Could not reuse OpenCode at $existing. Setup will use npm." }
    }
    if (!$npm) {
        if ($npmError) {
            Write-StepDetail "Could not use npm. $npmError Check the npm configuration and retry."
            return 'Action'
        }
        $nodeStatus = $result[$packages.nodejs.name]
        if ($nodeStatus -eq 'Planned') {
            Write-StepDetail 'OpenCode installs after Node.js provides npm.'
            return 'Planned'
        }
        Write-StepDetail 'OpenCode requires npm. Select Node.js or make an existing npm installation available.'
        if ($nodeStatus -in 'Restart', 'Failed', 'Action', 'Blocked', 'Skipped') { return 'Blocked' }
        return 'Action'
    }
    Write-StepDetail 'OpenCode CLI requires internet access to install @opencode/cli from npm.'
    if (!$Apply) { return 'Planned' }

    Write-StepProgress 'Installing'
    $arguments = if ($packagePresent) {
        Write-StepDetail 'Repairing the existing npm installation of OpenCode.'
        @('rebuild', '--global', '@opencode/cli')
    } else {
        @('install', '--global', '@opencode/cli@latest')
    }
    $arguments += @('--ignore-scripts=false', '--allow-scripts=@opencode/cli', '--foreground-scripts',
        '--fetch-retries=0', '--fetch-timeout=60000')
    try {
        Invoke-InstallCommand $npm $arguments 120 -LiveOutput
    } catch [OperationCanceledException] { throw }
    catch {
        Write-StepDetail "OpenCode setup could not finish. $($_.Exception.Message) Confirm internet access to the npm registry and retry."
        return 'Action'
    }
    Invoke-InstallCommand $opencode @('--version') 15 | Write-StepOutput
    Save-AppInstallReceipt 'opencode' (Get-InstalledFileIdentity $opencode)
    return Add-RecipeUserPath $prefix
}

function Invoke-DockerStep {
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).DockerRebootBoot }
    if ($marker -eq $boot) {
        Write-StepDetail 'Docker Desktop setup is staged and will finish after Windows restarts.'
        return 'Restart'
    }
    if ($Apply -and $marker) { Remove-ItemProperty -Path $stateKey -Name DockerRebootBoot }

    $desktop = @(Get-DockerDesktop)
    if ($desktop.Count -eq 0) {
        $installer = Get-VerifiedPayload $packages.docker
        if (!$Apply) { Write-StepDetail 'Plan: install Docker Desktop for the current user.'; return 'Planned' }
        Write-StepProgress 'Installing'
        $code = Get-ExitCode $installer @('install', '--quiet', '--user', '--backend=wsl-2', '--disable-analytics')
        Save-AppInstallReceipt 'docker' -PendingRestart:($code -eq 3010)
        if ($code -eq 3010) {
            Set-RebootMarker 'DockerRebootBoot'
            Write-StepDetail 'Docker Desktop setup is staged and will finish after Windows restarts.'
            return 'Restart'
        }
        $desktop = @(Get-DockerDesktop)
    }
    if ($desktop.Count -ne 1) { throw 'Expected a single Docker Desktop installation. Review the install scopes.' }
    $version = Get-FileVersion $desktop[0]
    if ($version -lt [version]$packages.docker.minimumVersion) {
        throw "Docker Desktop $version is older than the pilot version. Review the upgrade separately."
    }
    Write-StepDetail "Docker Desktop $version is present. Start it as the current user and complete first-run setup if needed."
    return 'Ready'
}

function Get-RegisteredPackage($package) {
    if (!$package.detect) { return }
    $uninstallKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and $_.DisplayName -match $package.detect } |
        Select-Object -First 1
}

function Invoke-FontsStep([IO.FileInfo[]]$files) {
    Add-Type -AssemblyName PresentationCore
    $fontDirectory = Join-Path $env:SystemRoot 'Fonts'
    $fontKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
    $registered = Get-Item -LiteralPath $fontKey
    $language = [Globalization.CultureInfo]::GetCultureInfo('en-US')
    $failed = $false
    $installed = $false
    try {
        foreach ($file in $files) {
            Assert-StepContinues
            try {
                $hash = (Get-FileHash -LiteralPath $file.FullName).Hash
                $font = [Windows.Media.GlyphTypeface]::new([uri]::new($file.FullName))
                $family = if ($font.Win32FamilyNames.ContainsKey($language)) { $font.Win32FamilyNames[$language] }
                    else { $font.Win32FamilyNames.Values | Select-Object -First 1 }
                $face = if ($font.Win32FaceNames.ContainsKey($language)) { $font.Win32FaceNames[$language] }
                    else { $font.Win32FaceNames.Values | Select-Object -First 1 }
                if (!$family) { throw 'The font has no Windows family name.' }
                $name = if ($face -and $face -ne 'Regular') { "$family $face" } else { $family }
                $name += if ($file.Extension -eq '.otf') { ' (OpenType)' } else { ' (TrueType)' }
                $destination = Join-Path $fontDirectory $file.Name
                $registeredFile = $registered.GetValue($name)
                if ($registeredFile) {
                    if (![IO.Path]::IsPathRooted($registeredFile)) {
                        $registeredFile = Join-Path $fontDirectory $registeredFile
                    }
                    if ((Test-Path -LiteralPath $registeredFile -PathType Leaf) -and
                        (Get-FileHash -LiteralPath $registeredFile).Hash -eq $hash) {
                        Write-StepDetail "Already installed for all users: $($file.Name)"
                        continue
                    }
                    throw "A different registration already exists for $name."
                }
                $exists = Test-Path -LiteralPath $destination
                if ($exists) {
                    if (!(Test-Path -LiteralPath $destination -PathType Leaf) -or
                        (Get-FileHash -LiteralPath $destination).Hash -ne $hash) {
                        throw 'A different file with that name already exists in the Windows Fonts folder.'
                    }
                    # Windows or another installer can register the same font under a different display name.
                    $alias = $registered.GetValueNames() | Where-Object {
                        $registered.GetValue($_) -in $file.Name, $destination
                    } | Select-Object -First 1
                    if ($alias) {
                        Write-StepDetail "Already installed for all users: $($file.Name)"
                        continue
                    }
                }
                if (!$Apply) {
                    Write-StepDetail "Install for all users: $($file.Name)"
                    $installed = $true
                    continue
                }
                Write-StepProgress 'Installing'
                if (!$exists) {
                    $temporary = Join-Path $fontDirectory ('.nav-win-' + [guid]::NewGuid().ToString('N') + '.tmp')
                    try {
                        [IO.File]::Copy($file.FullName, $temporary)
                        if ((Get-FileHash -LiteralPath $temporary).Hash -ne $hash) {
                            throw 'The font changed while it was being copied. Retry with a stable file.'
                        }
                        [IO.File]::Move($temporary, $destination)
                    } finally {
                        if ([IO.File]::Exists($temporary)) { Remove-Item -LiteralPath $temporary -Force }
                    }
                }
                try {
                    $null = New-ItemProperty -LiteralPath $fontKey -Name $name -Value $file.Name -PropertyType String
                } catch {
                    if (!$exists) { Remove-Item -LiteralPath $destination -Force }
                    throw
                }
                $installed = $true
                Write-StepDetail "Installed for all users: $($file.Name)"
            } catch {
                Write-StepDetail "$($file.Name): $($_.Exception.Message)"
                $failed = $true
            }
        }
    } finally {
        $registered.Dispose()
    }
    if ($Apply -and $installed) { Write-StepDetail 'Sign out and back in to use newly installed fonts.' }
    if ($failed) { return 'Failed' }
    if (!$Apply -and $installed) { return 'Planned' }
    return 'Ready'
}

function Find-PythonRuntime {
    foreach ($tag in '3.15', '3.15-64') {
        $key = Get-Item -LiteralPath "HKCU:\Software\Python\PythonCore\$tag\InstallPath" -ErrorAction SilentlyContinue
        $file = if ($key) { $key.GetValue('ExecutablePath') }
        if ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) { return $file }
    }
    $folder = Join-Path $env:LOCALAPPDATA 'Python\pythoncore-3.15-64'
    $file = Join-Path $folder 'python.exe'
    if ((Test-Path -LiteralPath (Join-Path $folder '__install__.json') -PathType Leaf) -and
        (Test-Path -LiteralPath $file -PathType Leaf)) { return $file }
}

function Find-ExistingPython([string]$runtime) {
    $legacy = Get-RegisteredPackage $packages.python
    $oldPath = $env:Path
    try {
        $env:Path += ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        $pythonPaths = (Get-Command python -CommandType Application -All -ErrorAction SilentlyContinue).Source
        $launcher = Find-ExistingCli @('py')
    } finally { $env:Path = $oldPath }

    $registrations = Get-Item -Path @(
        'HKCU:\Software\Python\*\*\InstallPath'
        'HKLM:\Software\Python\*\*\InstallPath'
        'HKLM:\Software\WOW6432Node\Python\*\*\InstallPath'
    ) -ErrorAction SilentlyContinue
    $registeredVersions = @{}
    $registeredPaths = foreach ($key in $registrations) {
        $file = $key.GetValue('ExecutablePath')
        $folder = $key.GetValue('')
        if (!$file -and $folder) { $file = Join-Path $folder 'python.exe' -ErrorAction SilentlyContinue }
        if ($file -and (Test-Path -LiteralPath $file -PathType Leaf -ErrorAction SilentlyContinue)) {
            $registeredVersions[$file] = (Get-ItemProperty -LiteralPath (Split-Path -Parent $key.PSPath) -Name SysVersion -ErrorAction SilentlyContinue).SysVersion
            $file
        }
    }

    $paths = @($runtime; $pythonPaths; $registeredPaths) | Where-Object { $_ } | Select-Object -Unique
    $versionedPath = $null
    $versions = @(foreach ($path in $paths) {
        $versionInfo = $null
        try { $versionInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo($path) } catch {
            # An app execution alias may have no readable version resource.
        }
        if ($versionInfo.ProductName -match '^Python( \d|$)' -and
            $versionInfo.ProductVersion -match '^\d+\.\d+\.\d+') {
            if (!$versionedPath) { $versionedPath = $path }
            $versionInfo.ProductVersion
        } elseif ($registeredVersions[$path] -match '^\d+\.\d+') {
            if (!$versionedPath) { $versionedPath = $path }
            $registeredVersions[$path]
        }
    })
    if ($legacy.DisplayName -match '^Python (\d+\.\d+\.\d+)') { $versions += $Matches[1] }
    $path = @($runtime; $versionedPath; $paths; $launcher) | Where-Object { $_ } | Select-Object -First 1
    if ($path -or $legacy) {
        [pscustomobject]@{
            Path = $path
            Identity = if ($legacy) {
                "$($legacy.PSPath)|$($legacy.DisplayVersion)|$($legacy.InstallDate)|$($legacy.InstallLocation)"
            } else {
                $fileIdentity = Get-InstalledFileIdentity $path
                if ($fileIdentity) { $fileIdentity } else { $path }
            }
            Version = ($versions | Select-Object -Unique) -join ', '
        }
    }
}

function Invoke-PythonStep {
    $package = $packages.python
    $pending = (Get-ItemProperty -LiteralPath $stateKey -ErrorAction SilentlyContinue).PythonSetupPending
    $python = Find-PythonRuntime
    if (!$python -or !$pending) {
        $existing = Find-ExistingPython $python
        if ($existing) {
            if ($existing.Version) {
                Write-StepDetail "Found Python $($existing.Version). Skipping installation."
            } else {
                Write-StepDetail "Found $($existing.Path). Skipping Python installation because a Python command is available. The runtime version could not be determined."
            }
            return 'Ready'
        }
    }
    if ($python) {
        Write-StepDetail "Finish configuring the installed Python runtime at $python."
    } else {
        $payload = Get-VerifiedPayload $package
        $runtimeZip = Get-VerifiedPayload $packages.pythonruntime
        $releaseManifest = Get-VerifiedPayload $packages.pythonindex
        Write-StepDetail "Install Python $($package.version) with the Python Install Manager and the local x64 runtime archive."
    }
    if (!$Apply) { return 'Planned' }

    $manager = Get-AppxPackage -Name PythonSoftwareFoundation.PythonManager
    if (!$manager) {
        $managerCommand = (Get-Command pymanager.exe -CommandType Application -ErrorAction SilentlyContinue).Source
        if (!$managerCommand -and !$python) {
            Assert-StepContinues
            Write-StepProgress 'Installing'
            Write-StepDetail "PowerShell: Add-AppxPackage -Path '$($payload.Replace("'", "''"))'"
            Add-AppxPackage -Path $payload
            $manager = Get-AppxPackage -Name PythonSoftwareFoundation.PythonManager
        }
    }
    if ($manager) {
        $managerCommand = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\$($manager.PackageFamilyName)\pymanager.exe"
    }
    if (!$managerCommand) { throw 'Windows did not register the Python Install Manager.' }

    if (!$python) {
        $release = Get-Content -LiteralPath $releaseManifest -Raw | ConvertFrom-Json
        $runtime = $release.versions | Where-Object id -eq 'pythoncore-3.15-64' | Select-Object -First 1
        if (!$runtime -or $runtime.'sort-version' -ne $package.version -or $runtime.hash.sha256 -ne $packages.pythonruntime.sha256) {
            throw 'The Python release manifest does not describe the bundled x64 runtime.'
        }
        $runtime.url = ([Uri]$runtimeZip).AbsoluteUri
        $index = Join-Path ([IO.Path]::GetTempPath()) ('nav-win-python-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            [IO.File]::WriteAllText($index, (@{ versions = @($runtime) } | ConvertTo-Json -Depth 10))
            if (!(Test-Path -LiteralPath $stateKey)) { New-Item -Path $stateKey -Force | Out-Null }
            New-ItemProperty -LiteralPath $stateKey -Name PythonSetupPending -Value 1 -PropertyType DWord -Force | Out-Null
            Write-StepProgress 'Installing'
            Invoke-InstallCommand $managerCommand @('install', '--yes', "--source=$index", "$($package.version)-64") -LiveOutput
        } finally { [IO.File]::Delete($index) }
        $python = Find-PythonRuntime
        if (!$python) { throw 'Python setup finished without a registered Python 3.15 runtime.' }
    }
    Write-StepProgress 'Verifying'
    Invoke-InstallCommand $python @('--version') 15 | Write-StepOutput
    Invoke-InstallCommand $python @('-m', 'pip', '--version') 15 | Write-StepOutput
    Write-StepProgress 'Configuring'
    Invoke-InstallCommand $managerCommand @('install', '--refresh') 15 -LiveOutput
    $aliases = Join-Path $env:LOCALAPPDATA 'Python\bin'
    if (Test-Path -LiteralPath $aliases -PathType Container) {
        Add-RecipeUserPath $aliases | Out-Null
    } else {
        Add-RecipeUserPath (Split-Path -Parent $python) | Out-Null
    }
    Save-AppInstallReceipt 'python' (Get-InstalledFileIdentity $python)
    Remove-ItemProperty -LiteralPath $stateKey -Name PythonSetupPending
    return 'Ready'
}

function Merge-DotNetSdkFiles([string]$source, [string]$destination) {
    Assert-StepContinues
    foreach ($entry in Get-ChildItem -LiteralPath $source -Force) {
        $target = Join-Path $destination $entry.Name
        if ($entry.PSIsContainer) {
            if ([IO.Directory]::Exists($target)) { Merge-DotNetSdkFiles $entry.FullName $target }
            else { [IO.Directory]::Move($entry.FullName, $target) }
        } elseif (![IO.File]::Exists($target)) {
            [IO.File]::Move($entry.FullName, $target)
        }
    }
}

function Invoke-DotNetSdkStep($package) {
    $root = Join-Path $env:ProgramFiles 'dotnet'
    $registered = (Get-ItemProperty 'HKLM:\SOFTWARE\dotnet\Setup\InstalledVersions\x64' -ErrorAction SilentlyContinue).InstallLocation
    if ($registered -and (Test-Path -LiteralPath (Join-Path $registered 'dotnet.exe') -PathType Leaf)) {
        $root = (Get-Item -LiteralPath $registered).FullName
    }
    $pending = Join-Path $root '.nav-win-sdk-pending'
    if ((Test-Path -LiteralPath (Join-Path $root 'dotnet.exe') -PathType Leaf) -and !(Test-Path -LiteralPath $pending)) {
        $sdk = Get-ChildItem -LiteralPath (Join-Path $root 'sdk') -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^10\.0\.\d+$' -and [IO.File]::Exists((Join-Path $_.FullName 'dotnet.dll')) } |
            Select-Object -First 1
        $desktop = Get-ChildItem -LiteralPath (Join-Path $root 'shared\Microsoft.WindowsDesktop.App') -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^10\.0\.\d+$' -and [IO.File]::Exists((Join-Path $_.FullName 'PresentationFramework.dll')) } |
            Select-Object -First 1
        if ($sdk -and $desktop) {
            Write-StepDetail "Reusing .NET SDK $($sdk.Name) and Desktop Runtime $($desktop.Name) at $root."
            return Add-RecipeUserPath $root
        }
    }

    $archive = Get-VerifiedPayload $package
    Write-StepDetail "Install .NET SDK $($package.version) and its Desktop Runtime from the offline ZIP."
    if (!$Apply) { return 'Planned' }

    Write-StepProgress 'Installing'
    $parent = Split-Path -Parent $root
    $staging = Join-Path $parent ('.nav-win-dotnet-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($staging) | Out-Null
    try {
        $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
        Invoke-InstallCommand $tar @('-xf', $archive, '-C', $staging) | Write-StepOutput
        Assert-StepContinues
        if ([IO.Directory]::Exists($root)) {
            # Move only missing entries. A cancelled merge is retried on the next apply.
            [IO.File]::WriteAllText($pending, $package.version)
            Merge-DotNetSdkFiles $staging $root
            [IO.File]::Delete($pending)
        } else {
            [IO.Directory]::Move($staging, $root)
        }
    } finally {
        if (Test-Path -LiteralPath $staging) {
            $resolved = (Resolve-Path -LiteralPath $staging).ProviderPath
            if ($resolved -eq $staging -and (Split-Path -Parent $resolved) -eq $parent) {
                Remove-Item -LiteralPath $resolved -Recurse -Force
            }
        }
    }
    return Add-RecipeUserPath $root
}

function Invoke-BundledPackage([string]$id, $package) {
    if ($id -eq 'dotnetsdk') { return Invoke-DotNetSdkStep $package }
    $markerName = "${id}RebootBoot"
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).$markerName }
    if ($marker -eq $boot) {
        Write-StepDetail 'Setup will finish after Windows restarts.'
        return 'Restart'
    }
    if ($Apply -and $marker) { Remove-ItemProperty -LiteralPath $stateKey -Name $markerName }

    $installed = Get-RegisteredPackage $package
    if ($installed) {
        Write-StepDetail "Reusing $($installed.DisplayName) $($installed.DisplayVersion)."
        return 'Ready'
    }
    $installer = Get-VerifiedPayload $package
    Write-StepDetail "Install version $($package.version) from $($package.file)."
    if (!$Apply) { return 'Planned' }

    Write-StepProgress 'Installing'
    $arguments = @($package.arguments | Where-Object { $_ })
    if ($package.type -eq 'msi') {
        $msi = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        $code = Get-ExitCode $msi (@('/i', ('"{0}"' -f $installer), '/qn', '/norestart') + $arguments)
    } else {
        if ($package.type -eq 'inno') {
            $arguments = @('/SP-', '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART',
                '/RESTARTEXITCODE=3010', '/NOCLOSEAPPLICATIONS', '/NORESTARTAPPLICATIONS') + $arguments
        }
        $code = Get-ExitCode $installer $arguments -WaitForInstallerOnly
    }
    if ($package.name) { Save-AppInstallReceipt $id -PendingRestart:($code -eq 3010) }
    if ($code -eq 3010) {
        Set-RebootMarker $markerName
        Write-StepDetail 'Setup will finish after Windows restarts.'
        return 'Restart'
    }
    $installed = Get-RegisteredPackage $package
    if (!$installed) { throw 'Setup finished, but Windows does not list the package as installed.' }
    Write-StepDetail "Detected $($installed.DisplayName) $($installed.DisplayVersion)."
    return 'Ready'
}

function Get-T3CommandVersion([string]$command) {
    if (!$command -or !(Test-Path -LiteralPath $command -PathType Leaf)) { return }
    try {
        $reported = Invoke-InstallCommand $command @('--version') 10 | Select-Object -First 1
        if ($reported -match '^t3 v(\d+\.\d+\.\d+(?:[-+][\w.+-]+)?)$') { return $Matches[1] }
    } catch [OperationCanceledException] { throw }
    catch { Write-StepDetail "Could not reuse the T3 command at $command." }
}

function Test-T3LauncherAvailableOffline([string]$path, [string]$t3Home) {
    if ($path -match '[\\/]_npx[\\/]' -or !(Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    if ([IO.Path]::GetExtension($path) -ne '.cmd' -or
        (Get-Content -LiteralPath $path -Raw) -notmatch 'node_modules[\\/]t3[\\/]') { return $true }

    # An npm shim downloads its matching runtime on first use, even for --version.
    $packageFile = Join-Path (Split-Path -Parent $path) 'node_modules\t3\package.json'
    if (!(Test-Path -LiteralPath $packageFile -PathType Leaf)) { return $false }
    $package = Get-Content -LiteralPath $packageFile -Raw | ConvertFrom-Json
    if ($package.name -ne 't3' -or $package.version -notmatch '^\d+\.\d+\.\d+(?:[-+][\w.+-]+)?$') { return $false }
    $runtimePath = Join-Path $t3Home "runtime\versions\$($package.version)"
    $sentinel = Join-Path $runtimePath '.install-complete'
    return ((Test-Path -LiteralPath (Join-Path $runtimePath 't3.exe') -PathType Leaf) -and
        (Test-Path -LiteralPath $sentinel -PathType Leaf) -and [IO.File]::ReadAllText($sentinel).Trim() -eq $package.version)
}

function Find-T3Command([string]$t3Home, [string]$bin, [string]$pathCommand) {
    $paths = if ($pathCommand) {
        $pathCommand
    } else {
        foreach ($directory in $bin, (Join-Path $t3Home 'bin'), (Join-Path $env:USERPROFILE '.t3\bin'),
            (Join-Path $env:USERPROFILE '.local\bin')) {
            (Join-Path $directory 't3.cmd'), (Join-Path $directory 't3.exe')
        }
    }
    $best = $null
    foreach ($path in $paths | Where-Object { $_ } | Select-Object -Unique) {
        try {
            if (!(Test-T3LauncherAvailableOffline $path $t3Home)) { continue }
        } catch {
            Write-StepDetail "Could not read the T3 launcher at $path."
            continue
        }
        $version = Get-T3CommandVersion $path
        if ($version) {
            $release = [version]($version -split '[-+]', 2)[0]
            if (!$best -or $release -gt $best.Release) {
                $best = [pscustomobject]@{ Path = $path; Version = $version; Release = $release }
            }
        }
    }
    return $best
}

function Find-T3CachedRuntime([string]$root, [string]$version) {
    $directory = Join-Path $root $version
    $command = Join-Path $directory 't3.exe'
    $sentinel = Join-Path $directory '.install-complete'
    if ((Test-Path -LiteralPath $sentinel -PathType Leaf) -and
        [IO.File]::ReadAllText($sentinel).Trim() -ceq $version -and
        (Get-T3CommandVersion $command) -ceq $version) {
        return $command
    }
}

function Install-T3BundledRuntime([string]$archive, [string]$serverRoot, [string]$version) {
    Write-StepProgress 'Installing'
    $versionPath = Join-Path $serverRoot $version
    if (Test-Path -LiteralPath $versionPath) {
        throw "An incomplete T3 Code runtime is already present at $versionPath. Review it before retrying."
    }
    [IO.Directory]::CreateDirectory($serverRoot) | Out-Null
    $temporary = Join-Path $serverRoot ([guid]::NewGuid().ToString())
    try {
        [IO.Directory]::CreateDirectory($temporary) | Out-Null
        $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
        Invoke-RecipeCommand $tar @('-xf', $archive, '-C', $temporary, '--strip-components=1') | Write-StepOutput
        $entry = Join-Path $temporary 't3.exe'
        if ((Get-T3CommandVersion $entry) -cne $version) {
            throw 'The extracted T3 Code runtime reported an unexpected version.'
        }
        # The vendor service installer recognizes this marker after validating a pinned runtime.
        [IO.File]::WriteAllText((Join-Path $temporary '.install-complete'), $version)
        for ($attempt = 0; ; $attempt++) {
            try {
                [IO.Directory]::Move($temporary, $versionPath)
                break
            } catch [UnauthorizedAccessException], [IO.IOException] {
                # The runtime or scanner can briefly hold the extracted files open.
                if ($attempt -ge 5 -or (Test-Path -LiteralPath $versionPath)) { throw }
                Start-Sleep -Seconds 1
            }
        }
        return Join-Path $versionPath 't3.exe'
    } finally {
        if (Test-Path -LiteralPath $temporary) {
            $resolved = (Resolve-Path -LiteralPath $temporary).ProviderPath
            if ($resolved -eq $temporary -and (Split-Path -Parent $resolved) -eq $serverRoot) {
                Remove-Item -LiteralPath $resolved -Recurse -Force
            }
        }
    }
}

function Invoke-T3Provisioning([string]$t3Home, [string]$bin, [switch]$DesktopChecked) {
    $serverPackage = $packages.t3cli
    $minimum = [version]$serverPackage.version
    $serverRoot = Join-Path $t3Home 'runtime\versions'
    $desktop = Get-RegisteredPackage $packages.t3code
    $desktopRelease = if ($desktop.DisplayVersion -match '^v?(\d+\.\d+\.\d+)' -or
        $desktop.DisplayName -match '\b(\d+\.\d+\.\d+)') { [version]$Matches[1] }
    $desktopBundleRelease = [version]$packages.t3code.version
    $task = Get-T3ServiceTask
    if ($task -and !(Test-T3TaskHome $task $t3Home)) {
        Write-StepDetail "The existing T3 Code task does not match the current Windows user and T3 home ($t3Home). Review it before retrying."
        return 'Action'
    }

    $pathCommand = Find-ExistingCli @('t3')
    $launcher = Find-T3Command $t3Home $bin $pathCommand
    if ($desktopRelease -gt $desktopBundleRelease -and (!$launcher -or $launcher.Release -lt $desktopRelease)) {
        $commandVersion = if ($launcher) { "t3 v$($launcher.Version)" } elseif ($pathCommand) { 'an unverified t3 on PATH' } else { 'no t3 command' }
        Write-StepDetail "Detected T3 Code desktop $($desktop.DisplayVersion), $commandVersion, and offline bundle $($packages.t3code.version). Enable or refresh the desktop app's t3 command and align the background service to that version. Update the desktop app and CLI together if an update is available, then retry."
        return 'Action'
    }
    if ($pathCommand -and (!$launcher -or $launcher.Release -lt $minimum)) {
        Write-StepDetail "The t3 command on PATH at $pathCommand could not be verified at version $minimum or later. Update that command or adjust PATH to use the intended launcher, then retry."
        return 'Action'
    }
    if ($launcher -and $launcher.Release -lt $minimum) { $launcher = $null }
    if ($desktop -and !$desktopRelease -and !$launcher) {
        Write-StepDetail "Could not verify the installed T3 Code desktop version. Enable the desktop app's t3 command, then retry."
        return 'Action'
    }

    $taskProgram = if ($task) { Get-T3TaskProgram $task }
    $serviceVersion = if ($launcher -and $taskProgram -eq $launcher.Path -and
        [IO.Path]::GetExtension($taskProgram) -eq '.exe') {
        $launcher.Version
    } elseif ($taskProgram -and [IO.Path]::IsPathRooted($taskProgram) -and
        [IO.Path]::GetFullPath($taskProgram).StartsWith($serverRoot + '\', [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path -Leaf $taskProgram) -eq 't3.exe') { Get-T3CommandVersion $taskProgram }
    if ($task -and !$serviceVersion) {
        Write-StepDetail 'The existing T3 Code service version could not be verified. Review its task and runtime before retrying.'
        return 'Action'
    }
    if ($launcher -and $serviceVersion -and $launcher.Version -cne $serviceVersion) {
        Write-StepDetail "Detected t3 v$($launcher.Version) and background service v$serviceVersion. Use T3 Code's update or service installer to align the versions, then retry."
        return 'Action'
    }
    if ($serviceVersion -and [version]($serviceVersion -split '[-+]', 2)[0] -lt $minimum) {
        Write-StepDetail "The background service is v$serviceVersion. Update the T3 Code command and service to $minimum or later, then retry."
        return 'Action'
    }

    $targetVersion = if ($launcher) { $launcher.Version } elseif ($serviceVersion) { $serviceVersion } else { $serverPackage.version }
    $runtime = if (!$task -or !$launcher) { Find-T3CachedRuntime $serverRoot $targetVersion }
    $needsRuntime = (!$launcher -or !$task) -and !$runtime
    if ($needsRuntime -and $targetVersion -cne $serverPackage.version) {
        Write-StepDetail "T3 Code v$targetVersion needs a matching local runtime. The offline bundle provides v$($serverPackage.version). Install the matching T3 Code runtime or update the command and service together, then retry."
        return 'Action'
    }
    $probe = if ($serviceVersion) { $taskProgram } elseif ($runtime) { $runtime } else { $launcher.Path }
    $servicePlan = Invoke-T3ServiceConfiguration $probe $t3Home -ExpectedVersion $targetVersion -Preview
    if ($servicePlan -eq 'Action') { return $servicePlan }

    $launcherFolder = if ($launcher) { Split-Path -Parent $launcher.Path } else { $bin }
    if (!$pathCommand -and $launcherFolder.Contains(';')) {
        Write-StepDetail "The T3 launcher folder cannot be added to PATH because it contains a semicolon: $launcherFolder"
        return 'Action'
    }
    $newLauncher = Join-Path $bin 't3.cmd'
    if (!$launcher) {
        if (Test-Path -LiteralPath $newLauncher) {
            Write-StepDetail "Review the existing T3 launcher at $newLauncher. It will not be overwritten."
            return 'Action'
        }
        Write-StepDetail "Install the t3 shell command at $newLauncher."
    } else {
        Write-StepDetail "Reuse t3 v$($launcher.Version) at $($launcher.Path)."
    }
    $archive = if ($needsRuntime) {
        Write-StepDetail "Stage the T3 Code $($serverPackage.version) runtime from the offline bundle."
        Get-VerifiedPayload $serverPackage
    }
    if (!$DesktopChecked -and $targetVersion -ceq $serverPackage.version -and $desktopRelease -le $desktopBundleRelease) {
        $desktopResult = Invoke-BundledPackage 't3code' $packages.t3code
        if ($desktopResult -ne 'Ready') { return $desktopResult }
        if ($Apply -and !$desktop) {
            # Desktop setup can create a launcher. Recheck versions before staging or configuring.
            return Invoke-T3Provisioning $t3Home $bin -DesktopChecked
        }
    } elseif ($desktop -and !$DesktopChecked) {
        Write-StepDetail "Reuse $($desktop.DisplayName) $($desktop.DisplayVersion)."
    }
    if (!$Apply) {
        $pathPlan = if (!$pathCommand) { Add-RecipeUserPath $launcherFolder } else { 'Ready' }
        if ($launcher -and $pathPlan -eq 'Ready' -and $servicePlan -eq 'Ready') { return 'Ready' }
        return 'Planned'
    }
    if ($archive) {
        $runtime = Install-T3BundledRuntime $archive $serverRoot $serverPackage.version
    }
    $launcherPath = if ($launcher) { $launcher.Path } else { $newLauncher }
    if (!$launcher) {
        if (Test-Path -LiteralPath $newLauncher) {
            Write-StepDetail "Another T3 launcher appeared at $newLauncher. Review that file before retrying."
            return 'Action'
        }
        Invoke-InstallCommand $runtime @('install') 30 -LiveOutput | Out-Null
    }
    if ((Get-T3CommandVersion $launcherPath) -cne $targetVersion) {
        Write-StepDetail "Could not verify t3 v$targetVersion at $launcherPath. Review the launcher and background service versions, then retry."
        return 'Action'
    }
    if (!$pathCommand) { Add-RecipeUserPath $launcherFolder | Out-Null }
    $serviceCli = if ($task) { $taskProgram } else { $runtime }
    return Invoke-T3ServiceConfiguration $serviceCli $t3Home -ExpectedVersion $targetVersion
}

function Invoke-T3CodeStep {
    $oldHome = $env:T3CODE_HOME
    $oldBin = $env:T3CODE_INSTALL_BIN_DIR
    $oldPath = $env:Path
    try {
        $homePath = @($oldHome, [Environment]::GetEnvironmentVariable('T3CODE_HOME', 'User'),
            (Join-Path $env:USERPROFILE '.t3')) | Where-Object { ![string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1
        $bin = @($oldBin, [Environment]::GetEnvironmentVariable('T3CODE_INSTALL_BIN_DIR', 'User'),
            (Join-Path $env:USERPROFILE '.local\bin')) | Where-Object { ![string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1
        $env:T3CODE_HOME = [IO.Path]::GetFullPath($homePath.Trim())
        $env:T3CODE_INSTALL_BIN_DIR = [IO.Path]::GetFullPath($bin.Trim())
        $env:Path += ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        return Invoke-T3Provisioning $env:T3CODE_HOME $env:T3CODE_INSTALL_BIN_DIR
    } finally {
        $env:T3CODE_HOME = $oldHome
        $env:T3CODE_INSTALL_BIN_DIR = $oldBin
        $env:Path = $oldPath
    }
}

function Invoke-DockerSmokeTest {
    $desktop = Get-DockerDesktop
    $docker = Join-Path (Split-Path -Parent $desktop) 'resources\bin\docker.exe'
    $engine = 'npipe:////./pipe/dockerDesktopLinuxEngine'
    $ErrorActionPreference = 'Continue'
    $engineInfo = & $docker --host $engine info --format '{{.OSType}}/{{.Architecture}}' 2>$null
    $engineExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($engineExit -ne 0) {
        $message = 'Open Docker Desktop, complete any first-run prompts, and wait for its engine to start. Then retry verification.'
        if (!$Verify) { throw $message }
        Write-StepDetail $message
        return 'Action'
    }
    $engineInfo | Write-StepOutput

    $image = $packages.smokeImage
    $id = & $docker --host $engine image ls --no-trunc --quiet $image.tag
    if ($LASTEXITCODE -ne 0) { throw 'Could not query local Docker images.' }
    if (!$id) {
        $archive = Get-VerifiedPayload $image
        & $docker --host $engine load --input $archive | Write-StepOutput
        if ($LASTEXITCODE -ne 0) { throw 'Docker could not load the local image.' }
        $id = & $docker --host $engine image ls --no-trunc --quiet $image.tag
        if ($LASTEXITCODE -ne 0) { throw 'Could not identify the loaded Docker image.' }
    }
    # Docker's image stores report either the OCI manifest digest or the image config digest.
    if (@($id).Count -ne 1 -or $id -notin $image.ids) {
        throw "Local image $($image.tag) could not be matched to the pilot image. It was preserved."
    }
    & $docker --host $engine run --rm --pull=never --network=none $id | Write-StepOutput
    if ($LASTEXITCODE -ne 0) { throw 'The offline Docker container did not run successfully.' }
    Write-StepDetail 'Docker ran the local Hello World image with pulling and container networking disabled.'
    return 'Ready'
}

function Invoke-WslVerification {
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    & $wsl --status | Write-StepOutput
    if ($LASTEXITCODE -ne 0) { throw "WSL status returned exit code $LASTEXITCODE." }
    Write-StepDetail 'WSL reports that it is ready.'
    return 'Ready'
}

function Invoke-UbuntuVerification {
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    $name = $script:ubuntuRegistration.DistributionName
    Invoke-InstallCommand $wsl @('--distribution', $name, '--user', 'root', '--exec', '/usr/bin/true') 30 | Write-StepOutput
    Write-StepDetail "$name booted under WSL $($script:ubuntuRegistration.Version). Open it to set up your Linux user if needed."
    return 'Ready'
}

function Invoke-Step([string]$stepName, [scriptblock]$action) {
    if (!(Wait-InstallBoundary)) { return 'Queued' }
    $stepDetails = [System.Collections.Generic.List[string]]::new()
    $verification = $stepName.EndsWith(' verification') -or $stepName -eq 'Docker smoke test'
    $stepCanSkip = $InteractiveControl -and !$verification -and
        (!$configuration.Contains($stepName) -or $stepName -eq 'Windows Sandbox')
    $stepClock = [Diagnostics.Stopwatch]::StartNew()
    $status = if ($verification) { 'Verifying' }
        elseif ($Apply -and $configuration.Contains($stepName)) { 'Configuring' }
        else { 'Checking' }
    Write-StepProgress $status $stepName $(if ($stepCanSkip) { 'App' })
    try { $status = & $action } catch [OperationCanceledException] {
        Write-StepDetail $_.Exception.Message
        $status = 'Skipped'
    } catch [System.IO.FileNotFoundException] {
        Write-StepDetail $_.Exception.Message
        $status = if ($ResultJson) { 'Action' } else { 'Failed' }
    } catch {
        if ($structured) { Write-StepDetail $_.Exception.Message }
        else { Write-Warning "${stepName}: $($_.Exception.Message)" }
        $status = 'Failed'
    } finally {
        if ($structured) { $stepDetailsByName[$stepName] = $stepDetails.ToArray() }
    }
    Write-StepProgress $status
    return $status
}

if ($InventoryJson) {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    [pscustomobject]@{ Apps = @(Get-AppInventory); Settings = Get-RecipeInventory } | ConvertTo-Json -Compress -Depth 4
    exit
}

$mutex = [Threading.Mutex]::new($false, 'Global\nav-win-offline-pilot')
$locked = $false
try {
    if ($Apply) {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Another nav-win pilot run is active.' }
        Complete-AppInstallReceipts
    }
    $result = [ordered]@{}
    $fontsFolder = Join-Path $PSScriptRoot '..\fonts'
    if (Test-Path -LiteralPath $fontsFolder -PathType Container) {
        $fontFiles = @(Get-ChildItem -LiteralPath $fontsFolder -File |
            Where-Object Extension -in '.ttf', '.otf')
        if ($fontFiles.Count) {
            $result.Fonts = Invoke-Step 'Fonts' { Invoke-FontsStep $fontFiles }
        }
    }
    if ($selection | Where-Object { $_ -in 'WSL', 'Ubuntu', 'Docker' }) {
        $result.WSL = Invoke-Step 'WSL' ${function:Invoke-WslStep}
    }
    if ($result.WSL -eq 'Planned' -and !$structured) {
        Write-Host 'Ubuntu and Docker depend on the WSL setup and restart.'
    }
    if ('Ubuntu' -in $selection) {
        $result.Ubuntu = if ($result.WSL -in 'Ready', 'Planned') { Invoke-Step 'Ubuntu' ${function:Invoke-UbuntuStep} }
            else { Set-SkippedStep 'Ubuntu' 'Finish WSL setup before installing Ubuntu.' }
    }
    if ('Docker' -in $selection) {
        $result.Docker = if ($result.WSL -in 'Ready', 'Planned') { Invoke-Step 'Docker' ${function:Invoke-DockerStep} }
            else { Set-SkippedStep 'Docker' 'Finish WSL setup before installing Docker Desktop.' }
    }
    if ('Git' -in $selection) { $result.Git = Invoke-Step 'Git' ${function:Invoke-GitStep} }
    if ('Codex' -in $selection) { $result.Codex = Invoke-Step 'Codex' ${function:Invoke-CodexStep} }
    if ('Greenshot' -in $selection) { $result.Greenshot = Invoke-Step 'Greenshot' ${function:Invoke-GreenshotStep} }
    if ('T3Code' -in $selection) {
        $result['T3 Code'] = Invoke-Step 'T3 Code' ${function:Invoke-T3CodeStep}
    }
    if ('Sandbox' -in $selection) {
        $result['Windows Sandbox'] = Invoke-Step 'Windows Sandbox' ${function:Enable-RecipeSandbox}
    }
    $dependencyNames = @{ dotnetsdk = '.NET SDK 10 (x64)'; vcredist = 'Visual C++ Redistributable (x64)' }
    foreach ($id in $selection | Select-Object -Unique) {
        $package = $packages.PSObject.Properties[$id].Value
        if (!$package.type -or $id -eq 'T3Code') { continue }
        $waiting = @(foreach ($dependency in $package.requires) {
            $dependencyName = $dependencyNames[$dependency]
            if (!$result.Contains($dependencyName)) {
                $result[$dependencyName] = Invoke-Step $dependencyName { Invoke-BundledPackage $dependency $packages.$dependency }
            }
            if ($result[$dependencyName] -ne 'Ready') { $dependencyName }
        })
        $result[$package.name] = Invoke-Step $package.name {
            if ($waiting.Count) {
                Write-StepDetail "Waiting for $($waiting -join ', ')."
                if ($Apply -or ($waiting | Where-Object { $result[$_] -ne 'Planned' })) { return 'Blocked' }
            }
            if ($package.type -eq 'python-manager') { return Invoke-PythonStep }
            Invoke-BundledPackage $id $package
        }
    }
    if ('OpenCode' -in $selection) { $result.OpenCode = Invoke-Step 'OpenCode' ${function:Invoke-OpenCodeStep} }
    foreach ($name in $configuration.Keys) {
        $result[$name] = Invoke-Step $name $configuration[$name]
    }
    if ($Verify -and $Selected -ne 'None') {
        $checks = [ordered]@{}
        if ($result.Contains('WSL')) { $checks.WSL = ${function:Invoke-WslVerification} }
        if ('Ubuntu' -in $selection) { $checks.Ubuntu = ${function:Invoke-UbuntuVerification} }
        if ('Docker' -in $selection) { $checks.Docker = ${function:Invoke-DockerSmokeTest} }
        if ('Git' -in $selection) { $checks.Git = ${function:Invoke-GitVerification} }
        foreach ($name in $checks.Keys) {
            $check = "$name verification"
            if ($result[$name] -eq 'Ready') { $result[$check] = Invoke-Step $check $checks[$name] }
            else {
                $result[$check] = Set-SkippedStep $check "Waiting for $name setup."
            }
        }
    } elseif ($SmokeTest) {
        $result['Docker smoke test'] = 'Blocked'
        if ($result.Docker -eq 'Ready') {
            $result['Docker smoke test'] = Invoke-Step 'Docker smoke test' ${function:Invoke-DockerSmokeTest}
        }
    }
    if ('PostgreSQL' -in $selection) {
        $result.PostgreSQL = if ($result.Values -contains 'Restart') {
            Set-SkippedStep 'PostgreSQL' 'PostgreSQL runs after the other components finish following the restart.' 'Deferred'
        } else { Invoke-Step 'PostgreSQL' ${function:Invoke-PostgreSqlStep} }
    }
    if ($structured) {
        $steps = foreach ($name in $result.Keys) {
            $details = if ($stepDetailsByName.ContainsKey($name)) { $stepDetailsByName[$name] }
                elseif ($result[$name] -eq 'Blocked' -and $result.WSL -eq 'Restart') {
                    'Setup needs WSL after this restart. If its installer requests another restart, nav-win will show it after setup.'
                }
                elseif ($result[$name] -eq 'Blocked') { 'Resolve the WSL setup issue, then retry.' }
                elseif ($result[$name] -eq 'Queued') { 'Waiting for an updated plan.' }
            [pscustomobject]@{
                Name = $name
                Status = $result[$name]
                Details = @($details)
                IsConfiguration = $configuration.Contains($name)
            }
        }
        [pscustomobject]@{
            Steps = @($steps)
            RestartRequired = ($result.Values -contains 'Restart')
            Paused = $script:editRequested
        } |
            ConvertTo-Json -Compress -Depth 4
    } else {
        [pscustomobject]$result | Format-List | Out-Host
    }
    if ($result.Values -contains 'Failed') { exit 1 }
    if ($result.Values -contains 'Restart') { exit 3010 }
    if ($result.Values -contains 'Action' -or $result.Values -contains 'BitLockerSetup') { exit 2 }
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
