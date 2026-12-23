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
    [ValidatePattern('^(None|[A-Za-z0-9]+(,[A-Za-z0-9]+)*)$')]
    [string]$Selected = 'WSL,Ubuntu,Docker',
    [switch]$ReadPreferences,
    [switch]$ResumingPreferences
)

$ErrorActionPreference = 'Stop'
$packages = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'packages.json') -Raw | ConvertFrom-Json
if (!$BundlePath) { $BundlePath = Join-Path $PSScriptRoot '..\pilot-x64' }
$bundle = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BundlePath)
$stateKey = 'HKCU:\Software\nav-win\OfflinePilot'
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('o')
$windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -or $windows.DisplayVersion -ne '26H2' -or
    $windows.EditionID -notin 'Professional', 'Enterprise') {
    throw 'This pilot targets x64 Windows 11 26H2 Pro and Enterprise.'
}
if ($SmokeTest -and !$Apply) {
    throw 'Use -Apply with -SmokeTest to allow the local test image to be loaded and run.'
}
if ($PreviewJson -and $Apply) {
    throw '-PreviewJson is only available for read-only previews.'
}
if ($Verify -and !$Apply) { throw '-Verify requires -Apply.' }

$structured = $PreviewJson -or $ResultJson
$selection = $Selected.Split(',')
foreach ($id in $selection) {
    if ($id -ne 'None' -and !$packages.PSObject.Properties[$id].Value.name) { throw "Unknown component: $id" }
    if ($id -eq 'None' -and $selection.Count -gt 1) { throw 'None must be selected by itself.' }
}
$preferences = if ($ReadPreferences) {
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::ReadLine())) | ConvertFrom-Json
}
. (Join-Path $PSScriptRoot 'RecipeConfiguration.ps1')
$configuration = Get-RecipeActions
if ($SmokeTest -and 'Docker' -notin $selection) { throw '-SmokeTest requires Docker in the selection.' }
$stepDetailsByName = @{}
if ($structured) { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) }

function Write-StepDetail([string]$message) {
    if ($structured) { $stepDetails.Add($message) }
    else { Write-Host $message }
}

function Write-StepOutput {
    process {
        if ($structured) { $stepDetails.Add([string]$_) }
        else { $_ | Out-Host }
    }
}

function Write-StepProgress([string]$status) {
    if ($ResultJson) { [Console]::Error.WriteLine("NAVWIN_PROGRESS $status`t$stepName") }
}

function Get-VerifiedPayload($package) {
    $path = Join-Path $bundle $package.file
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        throw [System.IO.FileNotFoundException]::new("Missing payload: $path. Reconnect the bundle and click Apply and verify.")
    }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $package.sha256) {
        throw "SHA-256 mismatch: $path"
    }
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
    $process = Start-Process -FilePath $file -ArgumentList $arguments -Wait:(!$WaitForInstallerOnly) -PassThru
    if ($WaitForInstallerOnly) { $process.WaitForExit() }
    Write-StepDetail "$(Split-Path -Leaf $file) returned exit code $($process.ExitCode)."
    if ($process.ExitCode -notin 0, 3010) {
        throw "$(Split-Path -Leaf $file) returned exit code $($process.ExitCode)."
    }
    return $process.ExitCode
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

    Set-RebootMarker 'RebootBoot'
    if (!$version) {
        Write-StepProgress 'Installing'
        $msi = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        [void](Get-ExitCode $msi @('/i', ('"{0}"' -f $installer), '/qn', '/norestart'))
    }
    if ($feature -eq 'Disabled') {
        Write-StepProgress 'Configuring'
        Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -All -NoRestart -WarningAction SilentlyContinue | Out-Null
    }
    Write-StepDetail 'Restart Windows, sign in as the same user, and reopen nav-win.'
    return 'Restart'
}

function Get-UbuntuRegistration {
    Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue |
        Get-ItemProperty | Where-Object DistributionName -EQ $packages.ubuntu.distribution
}

function Invoke-UbuntuStep {
    $name = $packages.ubuntu.distribution
    $distro = Get-UbuntuRegistration
    if (!$distro) {
        $path = Get-VerifiedPayload $packages.ubuntu
        if (!$Apply) { Write-StepDetail "Plan: install $name from the local image."; return 'Planned' }
        $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
        Write-StepProgress 'Installing'
        & $wsl --install --from-file $path --no-launch | Write-StepOutput
        if ($LASTEXITCODE -ne 0) { throw "Ubuntu installation returned exit code $LASTEXITCODE." }
        Write-StepDetail 'Ubuntu installation returned exit code 0.'
        $distro = Get-UbuntuRegistration
    } else {
        Write-StepDetail "Reusing $name for the current Windows user."
    }
    if (@($distro).Count -ne 1 -or $distro.Version -ne 2) {
        throw "Expected a single $name registration using WSL 2. Review the registered distributions."
    }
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
    $version = Invoke-RecipeCommand $git @('--version')
    if ($version -notmatch '^git version \d+\.\d+') { throw 'Git did not report a recognizable version.' }
    Write-StepDetail "$version at $git"
    return 'Ready'
}

function Get-PostgreSqlBin {
    $roots = @(
        Get-ChildItem 'HKLM:\SOFTWARE\PostgreSQL\Installations' -ErrorAction SilentlyContinue |
            Get-ItemProperty | ForEach-Object { $_.'Base Directory' } |
            Where-Object { $_ } | Sort-Object -Unique
    )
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
        if ((Get-ExitCode $installer $packages.greenshot.arguments -WaitForInstallerOnly) -eq 3010) {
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
    if (!(Test-Path -LiteralPath $codex -PathType Leaf)) {
        Write-StepDetail 'Codex CLI requires internet access to install from OpenAI.'
        if (!$Apply) { return 'Planned' }
        Write-StepProgress 'Installing'
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $command = '$ErrorActionPreference = ''Stop''; $env:CODEX_NON_INTERACTIVE = ''1''; Invoke-RestMethod -TimeoutSec 30 https://chatgpt.com/codex/install.ps1 | Invoke-Expression'
        try {
            Invoke-RecipeCommand $powershell @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', $command) |
                Write-StepOutput
        } catch {
            Write-StepDetail 'Codex setup failed. Confirm internet access to OpenAI and retry.'
            return 'Action'
        }
    }
    if (!(Test-Path -LiteralPath $codex -PathType Leaf)) {
        throw 'The OpenAI installer did not provide codex.exe in the standalone install directory.'
    }
    Invoke-RecipeCommand $codex @('--version') | Write-StepOutput
    return Add-RecipeUserPath $bin
}

function Find-OpenCodeNpm {
    $command = Get-Command npm.cmd -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $path = Join-Path $env:ProgramFiles 'nodejs\npm.cmd'
    if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
}

function Invoke-OpenCodeStep {
    $marker = if (Test-Path -LiteralPath $stateKey) { (Get-ItemProperty -LiteralPath $stateKey).OpenCodeNodeRebootBoot }
    if ($marker -eq $boot) {
        Write-StepDetail 'Restart Windows to finish Node.js setup before installing OpenCode.'
        return 'Restart'
    }
    if ($Apply -and $marker) { Remove-ItemProperty -LiteralPath $stateKey -Name OpenCodeNodeRebootBoot }

    $npm = Find-OpenCodeNpm
    if ($npm) {
        $prefix = Invoke-RecipeCommand $npm @('prefix', '--global')
        $opencode = Join-Path $prefix 'opencode.cmd'
        $package = Join-Path $prefix 'node_modules\@opencode\cli\package.json'
        if ((Test-Path -LiteralPath $package -PathType Leaf) -and (Test-Path -LiteralPath $opencode -PathType Leaf)) {
            $version = & $opencode --version
            if ($LASTEXITCODE -eq 0) {
                $version | Write-StepOutput
                return Add-RecipeUserPath $prefix
            }
        }
    } else {
        $nodeInstaller = Get-VerifiedPayload $packages.nodejs
        Write-StepDetail "Install Node.js $($packages.nodejs.version) from the offline bundle first."
    }
    Write-StepDetail 'OpenCode CLI requires internet access to install @opencode/cli from npm.'
    if (!$Apply) { return 'Planned' }

    if (!$npm) {
        Write-StepProgress 'Installing'
        $msi = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        if ((Get-ExitCode $msi @('/i', ('"{0}"' -f $nodeInstaller), '/qn', '/norestart')) -eq 3010) {
            Set-RebootMarker 'OpenCodeNodeRebootBoot'
            Write-StepDetail 'Restart Windows to finish Node.js setup before installing OpenCode.'
            return 'Restart'
        }
        $npm = Find-OpenCodeNpm
        if (!$npm) { throw 'Node.js setup finished without npm.cmd.' }
        $prefix = Invoke-RecipeCommand $npm @('prefix', '--global')
        $opencode = Join-Path $prefix 'opencode.cmd'
    }

    Write-StepProgress 'Installing'
    try {
        Invoke-RecipeCommand $npm @('install', '--global', '@opencode/cli@latest',
            '--ignore-scripts=false', '--allow-scripts=@opencode/cli', '--fetch-retries=0', '--fetch-timeout=60000') |
            Write-StepOutput
    } catch {
        Write-StepDetail 'OpenCode setup failed. Confirm internet access to the npm registry and retry.'
        return 'Action'
    }
    Invoke-RecipeCommand $opencode @('--version') | Write-StepOutput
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
    $uninstallKeys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and $_.DisplayName -match $package.detect } |
        Select-Object -First 1
}

function Invoke-BundledPackage([string]$id, $package) {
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

function Invoke-T3CodeStep {
    $serverPackage = $packages.t3cli
    $t3Home = if ($env:T3CODE_HOME) { $env:T3CODE_HOME } else { Join-Path $env:USERPROFILE '.t3' }
    $serverRoot = Join-Path $t3Home 'runtime\versions'
    $versionPath = Join-Path $serverRoot $serverPackage.version
    $server = Join-Path $versionPath 't3.exe'
    $sentinel = Join-Path $versionPath '.install-complete'
    $cached = (Test-Path -LiteralPath $server -PathType Leaf) -and
        (Test-Path -LiteralPath $sentinel -PathType Leaf) -and
        ([IO.File]::ReadAllText($sentinel).Trim() -eq $serverPackage.version)
    $bin = if (![string]::IsNullOrWhiteSpace($env:T3CODE_INSTALL_BIN_DIR)) {
        [IO.Path]::GetFullPath($env:T3CODE_INSTALL_BIN_DIR.Trim())
    } else { Join-Path $env:USERPROFILE '.local\bin' }
    $env:Path += ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $existing = Get-Command -Name t3 -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    $installCommand = $true
    $launcher = Join-Path $bin 't3.cmd'
    foreach ($candidate in @($existing.Source, $launcher) | Where-Object { $_ } | Select-Object -Unique) {
        if (!(Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        try {
            $version = Invoke-RecipeCommand $candidate @('--version') | Select-Object -First 1
        } catch {
            Write-StepDetail "Could not reuse the T3 command at $candidate."
            continue
        }
        if ($version -match '^t3 v(\d+\.\d+\.\d+)' -and [version]$Matches[1] -ge [version]$serverPackage.version) {
            $server = $candidate
            $cached = $true
            $installCommand = $false
            $bin = Split-Path -Parent $server
            Write-StepDetail "Reuse $version at $server."
            break
        }
    }
    $archive = $null
    if (!$cached) {
        $archive = Get-VerifiedPayload $serverPackage
        Write-StepDetail "Stage the T3 Code $($serverPackage.version) server from the offline bundle."
    }

    if ($installCommand) {
        Write-StepDetail "Install the t3 shell command in $bin."
    }
    Write-StepDetail 'Enable the T3 Code background service and LAN access, and configure the desktop client to use the service.'
    $status = Invoke-BundledPackage 't3code' $packages.t3code
    if ($status -ne 'Ready') { return $status }
    if (!$Apply) { return 'Planned' }
    if ($archive) {
        Write-StepProgress 'Installing'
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
            if (!(Test-Path -LiteralPath $entry -PathType Leaf)) {
                throw 'The verified T3 Code archive does not contain t3.exe.'
            }
            $version = Invoke-RecipeCommand $entry @('--version') | Select-Object -First 1
            if ($version -ne "t3 v$($serverPackage.version)") { throw 'The extracted T3 Code runtime reported an unexpected version.' }
            # The vendor service installer recognizes this marker after validating a pinned runtime.
            [IO.File]::WriteAllText((Join-Path $temporary '.install-complete'), $serverPackage.version)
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
        } finally {
            if (Test-Path -LiteralPath $temporary) {
                $resolved = (Resolve-Path -LiteralPath $temporary).ProviderPath
                if ($resolved -eq $temporary -and (Split-Path -Parent $resolved) -eq $serverRoot) {
                    Remove-Item -LiteralPath $resolved -Recurse -Force
                }
            }
        }
    }
    if ($installCommand) {
        Invoke-RecipeCommand $server @('install') | Write-StepOutput
    }
    Add-RecipeUserPath $bin | Out-Null
    $env:Path += ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $command = Get-RecipeCommand @('t3') 'T3 Code'
    Invoke-RecipeCommand $command @('--version') | Write-StepOutput
    return Start-T3LanService $server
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
    & $wsl --distribution $packages.ubuntu.distribution --user root --exec /usr/bin/true | Write-StepOutput
    if ($LASTEXITCODE -ne 0) { throw "Ubuntu failed to boot with exit code $LASTEXITCODE." }
    Write-StepDetail 'Ubuntu booted under WSL 2. Open Ubuntu to set up your Linux user if needed.'
    return 'Ready'
}

function Invoke-Step([string]$stepName, [scriptblock]$action) {
    $stepDetails = [System.Collections.Generic.List[string]]::new()
    $status = if ($stepName.EndsWith(' verification') -or $stepName -eq 'Docker smoke test') { 'Verifying' }
        elseif ($Apply -and $configuration.Contains($stepName)) { 'Configuring' }
        else { 'Checking' }
    Write-StepProgress $status
    try { $status = & $action } catch [System.IO.FileNotFoundException] {
        Write-StepDetail $_.Exception.Message
        $status = if ($ResultJson) { 'Action' } else { 'Failed' }
    } catch {
        if ($structured) { $stepDetails.Add($_.Exception.Message) }
        else { Write-Warning "${stepName}: $($_.Exception.Message)" }
        $status = 'Failed'
    } finally {
        if ($structured) { $stepDetailsByName[$stepName] = $stepDetails.ToArray() }
    }
    Write-StepProgress $status
    return $status
}

$mutex = [Threading.Mutex]::new($false, 'Global\nav-win-offline-pilot')
$locked = $false
try {
    if ($Apply) {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Another nav-win pilot run is active.' }
    }
    $result = [ordered]@{}
    if ($selection | Where-Object { $_ -in 'WSL', 'Ubuntu', 'Docker' }) {
        $result.WSL = Invoke-Step 'WSL' ${function:Invoke-WslStep}
    }
    if ($result.WSL -eq 'Planned' -and !$structured) {
        Write-Host 'Ubuntu and Docker depend on the WSL setup and restart.'
    }
    if ('Ubuntu' -in $selection) {
        $result.Ubuntu = if ($result.WSL -in 'Ready', 'Planned') { Invoke-Step 'Ubuntu' ${function:Invoke-UbuntuStep} }
            else { 'Blocked' }
    }
    if ('Docker' -in $selection) {
        $result.Docker = if ($result.WSL -in 'Ready', 'Planned') { Invoke-Step 'Docker' ${function:Invoke-DockerStep} }
            else { 'Blocked' }
    }
    if ('Git' -in $selection) { $result.Git = Invoke-Step 'Git' ${function:Invoke-GitStep} }
    if ('PostgreSQL' -in $selection) { $result.PostgreSQL = Invoke-Step 'PostgreSQL' ${function:Invoke-PostgreSqlStep} }
    if ('Codex' -in $selection) { $result.Codex = Invoke-Step 'Codex' ${function:Invoke-CodexStep} }
    if ('OpenCode' -in $selection) { $result.OpenCode = Invoke-Step 'OpenCode' ${function:Invoke-OpenCodeStep} }
    if ('Greenshot' -in $selection) { $result.Greenshot = Invoke-Step 'Greenshot' ${function:Invoke-GreenshotStep} }
    $result['T3 Code'] = Invoke-Step 'T3 Code' ${function:Invoke-T3CodeStep}
    if ('Sandbox' -in $selection) {
        $result['Windows Sandbox'] = Invoke-Step 'Windows Sandbox' ${function:Enable-RecipeSandbox}
    }
    $dependencyNames = @{ desktopruntime = '.NET Desktop Runtime 10'; vcredist = 'Visual C++ Redistributable (x64)' }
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
            Invoke-BundledPackage $id $package
        }
    }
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
                $result[$check] = 'Blocked'
                $stepDetailsByName[$check] = @("Waiting for $name setup.")
            }
        }
    } elseif ($SmokeTest) {
        $result['Docker smoke test'] = 'Blocked'
        if ($result.Docker -eq 'Ready') {
            $result['Docker smoke test'] = Invoke-Step 'Docker smoke test' ${function:Invoke-DockerSmokeTest}
        }
    }
    if ($result.Count -eq 0) {
        $result['Configuration'] = 'Blocked'
        $stepDetailsByName['Configuration'] = @('Select a component or a configuration preference.')
    }
    if ($structured) {
        $steps = foreach ($name in $result.Keys) {
            $details = if ($stepDetailsByName.ContainsKey($name)) { $stepDetailsByName[$name] }
                elseif ($result[$name] -eq 'Blocked' -and $result.WSL -eq 'Restart') {
                    'Setup needs WSL after this restart. If its installer requests another restart, nav-win will show it after setup.'
                }
                elseif ($result[$name] -eq 'Blocked') { 'Resolve the WSL setup issue, then retry.' }
            [pscustomobject]@{
                Name = $name
                Status = $result[$name]
                Details = @($details)
                IsConfiguration = $configuration.Contains($name)
            }
        }
        [pscustomobject]@{ Steps = @($steps); RestartRequired = ($result.Values -contains 'Restart') } |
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
