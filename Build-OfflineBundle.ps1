#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Destination,
    [switch]$CopyPayloads
)

$ErrorActionPreference = 'Stop'

function Add-BundleFile([string]$sourceFile, [string]$bundledFile) {
    if ($CopyPayloads) {
        [IO.File]::Copy($sourceFile, $bundledFile)
    } else {
        $sourceItem = Get-Item -LiteralPath $sourceFile
        if ($sourceItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "'$sourceFile' is a link or other reparse point. Stage a regular file or use -CopyPayloads."
        }
        try {
            $literalSource = [System.Management.Automation.WildcardPattern]::Escape($sourceFile)
            New-Item -ItemType HardLink -Path $bundledFile -Value $literalSource | Out-Null
            if ($sourceItem.IsReadOnly) { $readOnlySources.Add($sourceItem) }
        } catch {
            throw "Could not hard-link '$sourceFile'. Build on the same NTFS volume or use -CopyPayloads. $($_.Exception.Message)"
        }
    }
}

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
$readOnlySources = [Collections.Generic.List[IO.FileInfo]]::new()
try {
    $bundlePayloads = Join-Path $staging 'pilot-x64'
    [IO.Directory]::CreateDirectory($bundlePayloads) | Out-Null
    $bundleFonts = Join-Path $staging 'fonts'
    [IO.Directory]::CreateDirectory($bundleFonts) | Out-Null
    $build = Join-Path $PSScriptRoot 'app\bin\Release\net48'
    Get-ChildItem -LiteralPath $build | Copy-Item -Destination $staging -Recurse
    foreach ($payload in $payloads) {
        $file = Join-Path $source $payload.file
        $bundledFile = Join-Path $bundlePayloads $payload.file
        Add-BundleFile $file $bundledFile
        if ((Get-FileHash -LiteralPath $bundledFile -Algorithm SHA256).Hash -ne $payload.sha256) {
            throw "Bundled payload failed verification: $bundledFile"
        }
    }
    $sourceFonts = Join-Path $PSScriptRoot 'fonts'
    foreach ($file in (Get-ChildItem -LiteralPath $sourceFonts -File)) {
        Add-BundleFile $file.FullName (Join-Path $bundleFonts $file.Name)
    }
    [IO.Directory]::Move($staging, $target)
} finally {
    if (Test-Path -LiteralPath $staging) {
        $resolved = (Resolve-Path -LiteralPath $staging).ProviderPath
        if ($resolved -eq $staging -and (Split-Path -Parent $resolved) -eq $parent) {
            try {
                Remove-Item -LiteralPath $resolved -Recurse -Force
            } finally {
                # PowerShell can clear the read-only flag for every name of a hard-linked file.
                foreach ($file in $readOnlySources) {
                    $file.Refresh()
                    if ($file.Exists -and !$file.IsReadOnly) { $file.IsReadOnly = $true }
                }
            }
        }
    }
}
Write-Output (Join-Path $target 'nav-win.exe')
