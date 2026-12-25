# Build a portable nav-win bundle

Use a connected Windows machine with Windows PowerShell 5.1 and the .NET 10 SDK. The builder compiles the WPF app and packages it with verified local files. The app targets the .NET Framework included with Windows 11.

If you’re starting from GitHub, clone the repository and open its folder.

```powershell
git clone https://github.com/navidesma/nav-win.git
Set-Location nav-win
```

## Stage the packages

From the repository root, create a `pilot-x64` directory. For every entry in [`pilot/packages.json`](../pilot/packages.json) with a `file` field, stage that file under its exact manifest name. Use the `source` URL where provided. Some vendors serve updated installers at the same URL, so match the manifest’s version and SHA-256 as well as its filename.

| Manifest entry without a direct URL | Where to obtain the file |
| --- | --- |
| `oraclejdk` | Get the Windows x64 Installer for 24.0.2 from the [Oracle JDK 24 archive](https://www.oracle.com/java/technologies/javase/jdk24-archive-downloads.html). |
| `wsl` | Get `wsl.3.0.5.0.x64.msi` from [Microsoft’s WSL 3.0.5 release](https://github.com/microsoft/WSL/releases/tag/3.0.5). |
| `ubuntu` | Get `ubuntu-26.04.1-wsl-amd64.wsl` from [Canonical’s Ubuntu 26.04.1 images](https://releases.ubuntu.com/releases/26.04.1/). |
| `docker` | Get the Windows x86_64 installer from [Docker Desktop 4.103.0 release notes](https://docs.docker.com/desktop/release-notes/#41030). The manifest pins the installer bytes with SHA-256. |
| `smokeImage` | Export the pinned Linux amd64 [Hello World image](https://hub.docker.com/_/hello-world) as described below, or use an existing matching archive. |

The current builder includes every file-backed package, even when you intend to select only some apps in the wizard. Entries without a `file` are Windows features or optional online installs.

### Prepare the Docker test image

On a connected Docker engine running Linux containers, use the manifest’s first image ID, which is the pinned amd64 manifest digest. The runner expects the image to be tagged `hello-world:latest` inside the archive.

```powershell
$catalog = Get-Content .\pilot\packages.json -Raw | ConvertFrom-Json
$imageRef = "docker.io/library/hello-world@$($catalog.smokeImage.ids[0])"
docker pull --platform linux/amd64 $imageRef
docker image tag $imageRef $catalog.smokeImage.tag
docker image ls --no-trunc --quiet $catalog.smokeImage.tag
docker image save --output ".\pilot-x64\$($catalog.smokeImage.file)" $catalog.smokeImage.tag
Get-FileHash ".\pilot-x64\$($catalog.smokeImage.file)" -Algorithm SHA256
```

Check that the reported image ID matches one of `smokeImage.ids`. If this engine produces a different archive hash from the same verified image, set `smokeImage.sha256` to the new archive hash in your personal checkout. Keep the image IDs for the pinned image. [Docker image export reference](https://docs.docker.com/reference/cli/docker/image/save/)

## Build and copy

```powershell
.\Build-OfflineBundle.ps1
```

The builder checks for missing files and SHA-256 mismatches before compiling. It writes the wizard, scripts, installers, and fonts to `dist/nav-win`. Copy the entire folder to your USB drive and follow the [setup guide](using-nav-win.md).

The default build creates NTFS hard links to the staged installers and source fonts. Replace a staged file with a separate verified download when updating it so older bundles retain their original bytes. Use `-CopyPayloads` for independent files, another drive, or a staged symlink. Supply a destination that does not already exist.

```powershell
.\Build-OfflineBundle.ps1 -Destination E:\nav-win -CopyPayloads
```

For a **missing payload**, check the exact manifest filename under `pilot-x64`, including the extension. For a **hash mismatch**, check the version, architecture, and installer type from the official source. If the pinned version is no longer available, update the package in your own recipe after verifying the replacement and testing its install and detection behavior. See [Personalize the recipe](using-nav-win.md#personalize-the-recipe).
