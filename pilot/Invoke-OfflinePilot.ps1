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
    [ValidatePattern('^(None|(WSL|Ubuntu|Docker|Git)(,(WSL|Ubuntu|Docker|Git))*)$')]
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

function Get-ExitCode([string]$file, [string[]]$arguments) {
    $process = Start-Process -FilePath $file -ArgumentList $arguments -Wait -PassThru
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
