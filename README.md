# nav-win

**Windows, ready from day zero.**

nav-win is Navid Esmaeilzadeh’s personal recipe for a Windows developer and power-user workstation. It defines which apps to install, how to configure them, and which Windows defaults make the machine ready to use. Users can start with the recommended choices, skip apps, and add their own preferences.

## What it will do

1. **Build the package on a connected machine.** Choose what to carry, acquire official installers and their dependencies, and add any local files such as fonts.
2. **Run the package after signing in to Windows.** Open the wizard from the machine's single administrator account and approve Windows' elevation prompt if shown. Choose which bundled apps and settings to apply.
3. **Finish offline.** Install from local files, apply system and account preferences, and resume provisioning after any required restart.

The package can be carried on a USB drive or copied locally. If you want a debloated Windows install, we recommend preparing the machine with [WinUtil’s Win11 Creator](https://winutil.christitus.com/guides/win11creator/) and running nav-win after you sign in. Stock Windows is also supported.

The first milestone is a working desktop app on the **Windows 11 26H2 Enterprise x64** VM used for the offline pilot. The app will use the installers we already staged. Testing other Windows 11 editions comes after the app works on this baseline.

### Desktop workflow

- **One approved restart when possible.** Finish every selected change that can safely run before reboot, then explain what is ready and offer **Restart now** or **Later**.
- **Automatic resume after sign-in.** Reopen nav-win for the same account, verify completed steps, and continue the saved plan. If the bundle is missing, show how to reconnect it.
- **Detailed installation progress.** Show overall progress, the current action, and each step's status. Make installer results, exit codes, skipped steps, and retry instructions easy to inspect.

See [Project decisions](DECISIONS.md) for scope, architecture, and the proposed app catalog, and [Roadmap](ROADMAP.md) for milestones and acceptance criteria.

## Build and run the desktop app

On a Windows development machine with the .NET 10 SDK, build the WPF app with:

```powershell
dotnet build app/NavWin.csproj -c Release --source https://api.nuget.org/v3/index.json
```

Copy the contents of `app/bin/Release/net48` to the offline target, keeping the `pilot` and staged `pilot-x64` directories beside `nav-win.exe`. Open the app from the target administrator account.

1. Select the components you want. **Preview** checks the installed apps and local files.
2. Click **Apply and verify**. The window shows overall progress, the current operation, and results for each step. If Windows needs a restart, choose **Restart now** or **Later**. Keep the app and its `pilot` folder at the same path so nav-win can reopen at your next sign-in after restarting. Use the same Windows account. If automatic launch is unavailable, open nav-win yourself to resume.
3. Review the verification results. The runner checks WSL, boots Ubuntu, and runs the local Docker test image for the components you selected. If a payload is missing, reconnect the bundle and click **Apply and verify**. If Docker Desktop needs first-run setup, open it, review any prompts, and wait for the engine to start before retrying.

### Configuration and profiles

Open **Configuration and profiles** to select Windows settings and preferences for apps already installed. You can clear the component selection to configure the PC without running any installers. **Use preferences** previews the selected options, and **Apply and verify** asks you to confirm changes to existing settings.

- To install and configure Git in one run, put the x64 Git installer listed in [the pilot manifest](pilot/packages.json) in `pilot-x64`, select **Git** under Components, and enter a Git name and email in **Configuration and profiles**. A working Git installation is reused.
- For local VS Code packages and fonts, enter the folder containing the files. VS Code settings replacement keeps a backup beside the settings file. PostgreSQL PATH uses the installed folder containing `psql.exe`.
- Chrome completes its default-browser choice in Windows Settings. Greenshot may need to be closed during the shortcut change. WSL opens a Linux console if the chosen account needs to be created.
- Sandbox joins the same restart workflow as WSL. **Review automatic device encryption** opens Windows Settings for review. On a clean, unmanaged OS drive, nav-win applies and verifies the local startup policy from the [BitLocker recipe](DECISIONS.md#bitlocker-operating-system-drive-recipe). In the BitLocker wizard, enter and confirm the startup password. To save a recovery password, enter the path of an existing folder on a separate local drive, such as `E:\Backups` if that folder exists. Choose **Use only the startup password** to skip the recovery file. The wizard shows the drive status and the saved recovery file path when applicable. Restart when prompted, use the startup password to unlock Windows, then run **Apply and verify** again after encryption completes.
- Profiles store component choices, preference values, and paths to local files. Copy those files separately when moving a profile to another machine. Enter the BitLocker password in the wizard and the Linux password in its console.

## Run the offline pilot

The PowerShell pilot covers WSL 2, Ubuntu, and Docker Desktop and has been verified on Windows 11 26H2 Enterprise x64. Use a disposable VM with nested virtualization and 8 GB of guest RAM for Docker. Stage the files listed in [the pilot manifest](pilot/packages.json) in a folder named `pilot-x64` next to `pilot`, or supply their location with `-BundlePath`. Copy both folders to the target, disconnect it from the internet, and open Windows PowerShell as administrator from the account that will use Ubuntu and Docker.

```powershell
# Inspect what the runner would do.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\pilot\Invoke-OfflinePilot.ps1

# Install missing components from the bundle.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\pilot\Invoke-OfflinePilot.ps1 -Apply
```

If the runner requests a reboot, restart Windows, sign in as the same user, and rerun the same command. It detects completed steps again and reuses compatible installs. Exit code `3010` means a reboot is needed. A failed step returns `1`. Ubuntu and Docker both depend on WSL, and either can proceed when the other fails.

Start Docker Desktop and complete any first-run prompts yourself. Then add `-SmokeTest` to the apply command to load the staged Hello World archive if needed and run it without pulling or container networking. Ubuntu is registered without first launch so you can create its Linux user when you open it.
