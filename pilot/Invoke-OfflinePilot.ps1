#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$BundlePath = (Join-Path $PSScriptRoot '..\pilot-x64'),
    [switch]$Apply,
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'
$packages = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'packages.json') -Raw | ConvertFrom-Json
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

function Get-VerifiedPayload($package) {
    $path = Join-Path $bundle $package.file
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Missing payload: $path. Reconnect or locate the bundle and rerun."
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
    if ($process.ExitCode -notin 0, 3010) {
        throw "$(Split-Path -Leaf $file) returned exit code $($process.ExitCode)."
    }
    return $process.ExitCode
}

function Set-RebootMarker {
    if (!(Test-Path -LiteralPath $stateKey)) {
        New-Item -Path $stateKey -Force | Out-Null
    }
    New-ItemProperty -Path $stateKey -Name RebootBoot -Value $boot -PropertyType String -Force | Out-Null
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
        Write-Host 'WSL requires a Windows restart. Restart, sign in as the same user, and rerun.'
        return 'Restart'
    }
    if ($feature -notin 'Enabled', 'Disabled') {
        throw "Virtual Machine Platform is in state $feature. Review Windows Features before retrying."
    }
    if ($Apply -and $marker) { Remove-ItemProperty -Path $stateKey -Name RebootBoot }

    $version = Get-WslVersion
    if ($version) {
        Write-Host "Detected WSL $version."
        if ($version -lt [version]$packages.wsl.minimumVersion) {
            throw "WSL $version needs a separately approved upgrade to at least $($packages.wsl.minimumVersion)."
        }
        if ($version -lt [version]$packages.wsl.version) {
            Write-Host "Reusing compatible WSL $version. The bundle contains $($packages.wsl.version) for a future upgrade test."
        }
    }
    if ($version -and $feature -eq 'Enabled') { return 'Ready' }

    if (!$version) { $installer = Get-VerifiedPayload $packages.wsl }
    if (!$Apply) {
        Write-Host "Plan: prepare WSL from local files as needed, then restart Windows."
        return 'Planned'
    }

    Set-RebootMarker
    if (!$version) {
        $msi = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        [void](Get-ExitCode $msi @('/i', ('"{0}"' -f $installer), '/qn', '/norestart'))
    }
    if ($feature -eq 'Disabled') {
        Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -All -NoRestart | Out-Null
    }
    Write-Host 'Restart Windows, sign in as the same user, and rerun the same command.'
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
        if (!$Apply) { Write-Host "Plan: install $name from the local image."; return 'Planned' }
        $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
        & $wsl --install --from-file $path --no-launch | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Ubuntu installation returned exit code $LASTEXITCODE." }
        $distro = Get-UbuntuRegistration
    } else {
        Write-Host "Reusing $name for the current Windows user."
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

function Invoke-DockerStep {
    $desktop = @(Get-DockerDesktop)
    if ($desktop.Count -eq 0) {
        $installer = Get-VerifiedPayload $packages.docker
        if (!$Apply) { Write-Host 'Plan: install Docker Desktop for the current user.'; return 'Planned' }
        $code = Get-ExitCode $installer @('install', '--quiet', '--user', '--backend=wsl-2', '--disable-analytics')
        if ($code -eq 3010) { Set-RebootMarker; return 'Restart' }
        $desktop = @(Get-DockerDesktop)
    }
    if ($desktop.Count -ne 1) { throw 'Expected a single Docker Desktop installation. Review the install scopes.' }
    $version = Get-FileVersion $desktop[0]
    if ($version -lt [version]$packages.docker.minimumVersion) {
        throw "Docker Desktop $version is older than the pilot version. Review the upgrade separately."
    }
    Write-Host "Docker Desktop $version is present. Start it as the current user and complete first-run setup if needed."
    return 'Ready'
}

function Invoke-DockerSmokeTest {
    $desktop = Get-DockerDesktop
    $docker = Join-Path (Split-Path -Parent $desktop) 'resources\bin\docker.exe'
    $engine = 'npipe:////./pipe/dockerDesktopLinuxEngine'
    & $docker --host $engine info --format '{{.OSType}}/{{.Architecture}}' | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Start Docker Desktop and complete its first-run setup, then rerun the test.' }

    $image = $packages.smokeImage
    $id = & $docker --host $engine image ls --no-trunc --quiet $image.tag
    if ($LASTEXITCODE -ne 0) { throw 'Could not query local Docker images.' }
    if (!$id) {
        $archive = Get-VerifiedPayload $image
        & $docker --host $engine load --input $archive | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Docker could not load the local image.' }
        $id = & $docker --host $engine image ls --no-trunc --quiet $image.tag
        if ($LASTEXITCODE -ne 0) { throw 'Could not identify the loaded Docker image.' }
    }
    # Docker's image stores report either the OCI manifest digest or the image config digest.
    if (@($id).Count -ne 1 -or $id -notin $image.ids) {
        throw "Local image $($image.tag) could not be matched to the pilot image. It was preserved."
    }
    & $docker --host $engine run --rm --pull=never --network=none $id | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'The offline Docker container did not run successfully.' }
    return 'Ready'
}

function Invoke-Step([string]$name, [scriptblock]$action) {
    try { return & $action } catch {
        Write-Warning "${name}: $($_.Exception.Message)"
        return 'Failed'
    }
}

$mutex = [Threading.Mutex]::new($false, 'Global\nav-win-offline-pilot')
$locked = $false
try {
    if ($Apply) {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Another nav-win pilot run is active.' }
    }
    $result = [ordered]@{ WSL = (Invoke-Step 'WSL' ${function:Invoke-WslStep}); Ubuntu = 'Blocked'; Docker = 'Blocked' }
    if ($result.WSL -in 'Ready', 'Planned') {
        if ($result.WSL -eq 'Planned') { Write-Host 'Ubuntu and Docker depend on the WSL setup and restart.' }
        $result.Ubuntu = Invoke-Step 'Ubuntu' ${function:Invoke-UbuntuStep}
        $result.Docker = Invoke-Step 'Docker' ${function:Invoke-DockerStep}
    }
    if ($SmokeTest) {
        $result['Docker smoke test'] = 'Blocked'
        if ($result.Docker -eq 'Ready') {
            $result['Docker smoke test'] = Invoke-Step 'Docker smoke test' ${function:Invoke-DockerSmokeTest}
        }
    }
    [pscustomobject]$result | Format-List | Out-Host
    if ($result.Values -contains 'Failed') { exit 1 }
    if ($result.Values -contains 'Restart') { exit 3010 }
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
