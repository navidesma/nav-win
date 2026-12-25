# nav-win

**Windows, ready from day zero.**

nav-win is Navid Esmaeilzadeh’s personal recipe for a Windows developer and power-user workstation. It defines which apps to install, how to configure them, and which Windows defaults make the machine ready to use. Users can start with the recommended choices, skip apps, and add their own preferences.

## What it will do

1. **Build the package on a connected machine.** Stage the official installers and their dependencies.
2. **Run the package after signing in to Windows.** Open the wizard from the machine's single administrator account and approve Windows' elevation prompt if shown. Choose which bundled apps and settings to apply.
3. **Finish offline.** Install from local files, apply system and account preferences, and resume provisioning after any required restart.

The package can be carried on a USB drive or copied locally. If you want a debloated Windows install, we recommend preparing the machine with [WinUtil’s Win11 Creator](https://winutil.christitus.com/guides/win11creator/) and running nav-win after you sign in. Stock Windows is also supported.

The offline pilot baseline is **Windows 11 26H2 Enterprise x64**. nav-win accepts x64 Windows 11 Pro and Enterprise starting with 24H2. Individual components may require Windows features or virtualization that the current environment lacks.

### Desktop workflow

- **One approved restart when possible.** Finish every selected change that can safely run before reboot, then explain what is ready and offer **Restart now** or **Later**.
- **Automatic resume after sign-in.** Reopen nav-win for the same account, verify completed steps, and continue the saved plan. If the bundle is missing, show how to reconnect it.
- **Detailed installation progress.** Overall progress stays visible while you scroll through per-step details, including PowerShell commands and installer exit codes.
- **Pause, skip, and reapply.** Pause after the current step, then resume or use **Back** to change the plan. **Apply and verify** reuses compatible installed apps. **Skip** appears when an app has been active for 30 seconds. Windows servicing may need to finish an operation already in progress.

See [Project decisions](DECISIONS.md) for scope, architecture, and the proposed app catalog, and [Roadmap](ROADMAP.md) for milestones and acceptance criteria.

## Build and run the desktop app

On a Windows development machine with the .NET 10 SDK and the installers staged in `pilot-x64`, build the complete portable installer with:

```powershell
.\Build-OfflineBundle.ps1
```

The builder verifies the staged installers and puts the app and its verified payloads in `dist/nav-win`. By default, the bundle hard-links each payload to the staged file in `pilot-x64` so builds on the same NTFS volume share one copy on disk. Keep staged payloads read-only in your workflow. To update a payload, stage a new file or replace the old file with a separate download so existing bundles keep their original bytes.

Use `-Destination` to build into a different directory and `-CopyPayloads` to build on another drive or create independent installer and font copies. Use copy mode if any staged file is a symbolic link. Copying a completed bundle to another PC or a USB drive copies the payloads along with the app. Open `nav-win.exe` from the account that will use the installed apps.

1. On **Apps**, select what to include. The **Already installed** badge identifies apps without a matching nav-win installation record. This can include apps installed by older nav-win releases.
2. On **Configuration**, review the selected settings, enter your Git identity if desired, and import or export profiles.
3. On **Installation and verification**, review the preview and click **Apply and verify**. If Windows needs a restart, choose **Restart now** or **Later**. Keep the bundle at the same path and sign back in to the same account so nav-win can resume. If Docker Desktop needs first-run setup, open it, complete its setup, and wait for the engine to start before retrying.

All apps are optional. Selecting Ubuntu or Docker Desktop also selects WSL 2. **Codex CLI (online)** and **OpenCode CLI (online)** require internet access when installing. Each online installer has a two-minute limit. If an online install fails, nav-win reports it and continues with independent steps. Click **Apply and verify** to retry. If npm is missing, select **Node.js 26.15.1** alongside OpenCode.

nav-win reuses an existing Ubuntu WSL distribution regardless of release. When several are installed, it prefers the WSL default if it can identify it as Ubuntu. Preview leaves stopped distributions alone. Apply checks unidentified distributions before installing the bundled image and reports any it cannot identify.

The bundle includes the Visual C++ Redistributable for OBS Studio and the .NET 10 SDK ZIP, which includes the Desktop Runtime for HandBrake. nav-win reuses an existing .NET 10 SDK and Desktop Runtime when both are available in the x64 .NET installation. Python 3.15.3 uses the Python Install Manager, x64 runtime archive, and release manifest listed in [the pilot manifest](pilot/packages.json).

Select **T3 Code** to install or reuse its desktop client, shell command, and background service. nav-win checks `PATH`, the desktop launcher folder, and the standalone launcher folders. It uses the bundle for missing components and only changes service, desktop, or firewall settings that need setup. A disabled task, a service registered for another T3 home, or a custom `T3CODE_HOST` binding requires review before LAN setup. If provisioning adds `t3` to your user `PATH`, sign out and back in to refresh it.

Bundles include the [Vazirmatn v33.003 variable font](https://github.com/rastikerdar/vazirmatn/tree/v33.003) and its [SIL Open Font License](fonts/OFL.txt). The builder hard-links files from the repository's `fonts` folder by default. To add fonts to a bundle, put your `.ttf` and `.otf` files directly in the `fonts` folder next to `nav-win.exe`. **Apply and verify** installs those fonts and Vazirmatn for all Windows users. Sign out and back in to use newly installed fonts. nav-win skips matching installed fonts and reports conflicts with existing fonts.

### Configuration and profiles

Chrome as the default browser, Windows Sandbox, UAC Never notify, and a machine-wide Windows PowerShell policy of Bypass are selected by default. Device encryption review and BitLocker setup are available by choice.

- **Configuration** shows the current global Git name and email below the editable fields. Enter values to change them. To install and configure Git in one run, also select **Git** on **Apps**. A working Git installation is reused.
- Windows settings show the detected Sandbox and UAC state, the machine-wide Windows PowerShell default, and the effective policy for the current user. A per-user or Group Policy override can take precedence over the machine default. If an older saved plan resumes and the machine default needs to change, review the setting and click **Apply and verify**.
- **PostgreSQL** runs at the end of provisioning when selected. If an earlier step needs a restart, PostgreSQL waits until provisioning resumes. For a fresh install, set the database password in the PostgreSQL setup window and keep **Command Line Tools** selected. nav-win adds the detected `bin` directory to your user PATH if needed.
- The default-browser option uses an existing or selected Chrome installation. Confirm the choice in Windows Settings.
- Select **Greenshot** under Components. nav-win installs it silently, enables startup at Windows sign-in, and assigns **Print Screen** to region capture in place of Windows Snipping Tool. These settings take effect at the next sign-in.
- Sandbox joins the same restart workflow as WSL. **Review automatic device encryption** opens Windows Settings for review. On a clean, unmanaged OS drive, nav-win applies and verifies the local startup policy from the [BitLocker recipe](DECISIONS.md#bitlocker-operating-system-drive-recipe). In the BitLocker wizard, enter and confirm the startup password. To save a recovery password, enter the path of an existing folder on a separate local drive, such as `E:\Backups` if that folder exists. Choose **Use only the startup password** to skip the recovery file. The wizard shows the drive status and the saved recovery file path when applicable. Restart when prompted, use the startup password to unlock Windows, then run **Apply and verify** again after encryption completes.
- Profiles store app choices and configuration preferences. Enter the BitLocker password in its wizard.

## Run the offline pilot

The PowerShell pilot covers WSL 2, Ubuntu, and Docker Desktop and has been verified on Windows 11 26H2 Enterprise x64. Use a disposable VM with nested virtualization and 8 GB of guest RAM for Docker. Stage the files listed in [the pilot manifest](pilot/packages.json) in a folder named `pilot-x64` next to `pilot`, or supply their location with `-BundlePath`. Copy both folders to the target, disconnect it from the internet, and open Windows PowerShell as administrator from the account that will use Ubuntu and Docker.

On Hyper-V, PowerShell Direct can copy the bundle and collect results while the guest network adapter is disconnected. For desktop checks and installers with a window, schedule the runner as an interactive task for the signed-in test user. After enabling WSL or Windows Sandbox, wait for the guest console to finish configuring Windows features and reach sign-in. PowerShell Direct can reconnect while that work is still in progress.

```powershell
# Inspect what the runner would do.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\pilot\Invoke-OfflinePilot.ps1 -Selected WSL,Ubuntu,Docker

# Install missing components from the bundle.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\pilot\Invoke-OfflinePilot.ps1 -Selected WSL,Ubuntu,Docker -Apply
```

If the runner requests a reboot, restart Windows, sign in as the same user, and rerun the same command. It detects completed steps again and reuses compatible installs. Exit code `3010` means a reboot is needed. A failed step returns `1`. Ubuntu and Docker both depend on WSL, and either can proceed when the other fails.

Start Docker Desktop and complete any first-run prompts yourself. Then add `-SmokeTest` to the apply command to load the staged Hello World archive if needed and run it without pulling or container networking. Ubuntu is registered without first launch so you can create its Linux user when you open it.
