# Set up a Windows PC with nav-win

Use Windows 11 Pro or Enterprise x64, version 24H2 or later. For a fresh Windows install, we strongly recommend Chris Titus Tech’s WinUtil Win11 Creator to make a clean ISO from an official Microsoft image. A stock Windows install is also supported. [WinUtil guide](https://winutil.christitus.com/guides/win11creator/)

## Run the wizard

1. Sign in with the administrator account that will use the workstation. Open `nav-win.exe` from the complete [bundle](building.md) on your USB drive or a local disk and approve the Windows elevation prompt if shown.
2. On **Apps**, pick the tools you want. **Already installed** indicates that the app was detected without a matching nav-win installation record. **Apply and verify** reuses compatible installs. Selecting Ubuntu or Docker Desktop also selects WSL 2.
3. On **Configuration**, review the settings and enter your Git identity if desired. Import or export a profile to bring your app choices and settings to another PC.
4. On **Installation and verification**, inspect the preview and click **Apply and verify**. Expand the details to see tool output and installer exit codes.

If Windows needs a restart, select **Restart now** or **Later**. Keep the bundle at the same path and sign back in to the same account. nav-win reopens, checks completed work, and continues the saved plan. If the bundle has moved, reconnect or locate it when asked.

**Pause** takes effect after the current step. Resume the run or go **Back** to edit the plan. **Skip** appears after an app has been active for 30 seconds. Windows servicing may need to finish an operation already in progress.

## Review the recipe settings

- Enter new values to change your **Git identity**. The wizard shows the current global name and email. Select Git as well if you need to install it.
- Confirm **Chrome** in Windows Settings when asked. Selecting **Greenshot** enables it at sign-in and assigns **Print Screen** to region capture at the next sign-in.
- The default profile selects **Windows Sandbox**, **UAC Never notify**, and machine-wide **Windows PowerShell Bypass**. Review the current and proposed values and clear any changes you want to skip. Per-user settings or Group Policy can take precedence over the machine-wide PowerShell default. [UAC settings](https://learn.microsoft.com/en-us/windows/security/application-security/application-control/user-account-control/settings-and-configuration) · [PowerShell execution policies](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies)
- For **device encryption**, review the settings in Windows Settings. For opt-in **BitLocker** on a clean, unmanaged OS drive, nav-win checks and applies its [startup policy](../DECISIONS.md#bitlocker-operating-system-drive-recipe) before opening the password wizard. The wizard accepts an existing folder on a separate local drive for a recovery password backup and offers **Use only the startup password** where policy allows. After any requested restart, run **Apply and verify** again once encryption completes.
- Bundles include **Vazirmatn**. To include your own fonts, put `.ttf` or `.otf` files directly in the bundle’s `fonts` folder. **Apply and verify** installs them for all users, skips matching fonts, and reports conflicts. Sign out and back in to use newly installed fonts. [Vazirmatn license](../fonts/OFL.txt)

## Finish app-specific setup

- **Ubuntu** and **Docker** need WSL 2 and supported virtualization. nav-win reuses an existing Ubuntu distribution if it can identify one, preferring the WSL default when several are available. Open Ubuntu after setup to create its Linux user if needed.
- Open **Docker Desktop**, complete first-run setup, and wait for its engine to start before retrying verification. The local Hello World image lets the runner check the engine offline.
- **PostgreSQL** runs at the end of provisioning, after any restart requested by an earlier step. For a fresh install, set the database password in the installer and keep **Command Line Tools** selected. nav-win adds the detected `bin` directory to your user `PATH` as needed.
- When selected, **T3 Code** setup reuses the installed desktop and `t3` launcher when possible. The background service must match the command's version. If you have a newer desktop and the command is missing or older, enable or refresh the desktop app's shell command, align the service to the same version, and retry. Setup reports **Action required** when the service version differs or the matching runtime is unavailable offline.
- If T3 Code still has the previous service running after an update, run `t3 service restart` under the same Windows account, then retry. A disabled task, another T3 home, or a custom `T3CODE_HOST` binding requires review before LAN setup. Sign out and back in if nav-win adds `t3` to your user `PATH`.
- Nav-win sets the T3 Code scheduled task to run with highest privileges, including when it reuses an existing service. If the run level changes while the service is running, setup restarts it to apply the change.
- If the installed T3 command or background service is older than the bundled runtime, setup reports **Action required**. Update the command and service to matching versions at least as recent as the bundled runtime, then retry.
- **Codex CLI** and **OpenCode CLI** run their optional installers online and have a two-minute limit each. A failure leaves independent steps running. Use **Apply and verify** to retry. Select Node.js when installing OpenCode on a machine without npm.
- The bundle stages **Python’s install manager**, a Python 3.15.3 x64 runtime archive, and a release manifest for offline installation. nav-win skips Python installation if it finds `python` or `py` on PATH, including a Windows app alias, or finds a registered Python installation. The Apps screen shows the version when nav-win can determine it.
- The bundle includes the Visual C++ Redistributable for OBS Studio and the .NET 10 SDK with the Desktop Runtime for HandBrake. nav-win reuses compatible runtimes when it finds them.

## Personalize the recipe

For a different set of apps or settings, make your choices in the wizard and export a profile. For new package versions, different defaults, or new configuration steps, work in your own checkout. You can hand that checkout and a brief like this one to a coding agent.

> Keep Git, VS Code, WSL, and Ubuntu. Leave UAC and PowerShell policy at their existing values. Prefer Firefox. Show me the plan and the files you would change, then help me build and test my bundle.

Start with [the manifest](../pilot/packages.json) for installer versions, sources, filenames, and hashes. The [PowerShell runner](../pilot/Invoke-OfflinePilot.ps1) handles package detection and installation, [recipe configuration](../pilot/RecipeConfiguration.ps1) applies settings, and [the desktop wizard](../app/MainWindow.xaml) exposes them. Retest a changed package’s dependencies, installer flags, detection, and repeat-run behavior in a disposable Windows VM before using the bundle on a workstation. Share app preferences with your agent and enter credentials and recovery information in the installer or wizard.

## Run the PowerShell pilot

The offline pilot covers WSL 2, Ubuntu, and Docker Desktop. Use a disposable VM with nested virtualization and 8 GB of guest RAM for Docker. Stage the manifest files in `pilot-x64` next to `pilot` or supply their location with `-BundlePath`. Copy both folders to the target, disconnect it from the internet, and open Windows PowerShell as administrator from the account that will use Ubuntu and Docker.

```powershell
# Inspect the plan.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\pilot\Invoke-OfflinePilot.ps1 -Selected WSL,Ubuntu,Docker

# Install missing components from the bundle.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\pilot\Invoke-OfflinePilot.ps1 -Selected WSL,Ubuntu,Docker -Apply
```

Exit code `3010` means a restart is needed. Restart, sign in as the same user, and rerun the command. A failed step returns `1`. Ubuntu and Docker each depend on WSL, and either can proceed if the other fails.

After completing Docker’s first-run setup, add `-SmokeTest` to the apply command to run the local image without pulling or container networking. On Hyper-V, PowerShell Direct can copy the bundle and collect results with the guest network disconnected. Run desktop checks and interactive installers as the signed-in test user. After enabling WSL or Sandbox, wait for the guest console to reach sign-in before resuming the test.
