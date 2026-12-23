#Requires -Version 5.1
[CmdletBinding()]
param([string]$Destination)

$ErrorActionPreference = 'Stop'
if (!$Destination) { $Destination = Join-Path $PSScriptRoot 'dist\nav-win' }
$target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $target) { throw "Bundle destination already exists: $target" }

$source = Join-Path $PSScriptRoot 'pilot-x64'
$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'pilot\packages.json') -Raw | ConvertFrom-Json
$payloads = @($manifest.PSObject.Properties.Value | Where-Object file)
foreach ($payload in $payloads) {
    $file = Join-Path $source $payload.file
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing bundle payload: $file" }
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $payload.sha256) {
        throw "SHA-256 mismatch: $file"
    }
}

dotnet build (Join-Path $PSScriptRoot 'app\NavWin.csproj') -c Release
if ($LASTEXITCODE -ne 0) { throw "Release build failed with exit code $LASTEXITCODE." }

$parent = Split-Path -Parent $target
[IO.Directory]::CreateDirectory($parent) | Out-Null
$staging = Join-Path $parent ('.nav-win-' + [guid]::NewGuid().ToString())
try {
    $bundlePayloads = Join-Path $staging 'pilot-x64'
    [IO.Directory]::CreateDirectory($bundlePayloads) | Out-Null
    $build = Join-Path $PSScriptRoot 'app\bin\Release\net48'
    Get-ChildItem -LiteralPath $build | Copy-Item -Destination $staging -Recurse
    foreach ($payload in $payloads) {
        $file = Join-Path $source $payload.file
        $copy = Join-Path $bundlePayloads $payload.file
        Copy-Item -LiteralPath $file -Destination $copy
        if ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -ne $payload.sha256) {
            throw "Copied payload failed verification: $copy"
        }
    }
    [IO.Directory]::Move($staging, $target)
} finally {
    if (Test-Path -LiteralPath $staging) {
        $resolved = (Resolve-Path -LiteralPath $staging).ProviderPath
        if ($resolved -eq $staging -and (Split-Path -Parent $resolved) -eq $parent) {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
Write-Output (Join-Path $target 'nav-win.exe')
