# Roadmap

## Completed offline pilot

On the disconnected Windows 11 26H2 Enterprise x64 VM, the runner installed WSL 3.0.5, stopped for a real reboot, then installed Ubuntu 26.04.1 and Docker Desktop 4.103.0 from local files. A repeat run reused the existing installs and preserved Ubuntu's test file. Docker ran the local Hello World image with pulling and networking disabled. A separate missing-Ubuntu-payload test verified that Docker detection continued.

The pilot ran on build 26300.9974 with Hyper-V nested virtualization and 8 GB of guest startup RAM for Docker. Docker Engine 29.10.2 was tested after the user accepted Docker Desktop's first-run agreement.

The expanded bundle passed deployment and repeat runs on the disconnected Windows 11 26H2 Enterprise Hyper-V pilot. After the WSL and Windows Sandbox feature reboot, the runner reported all 31 offline component, prerequisite, and verification steps ready. The repeat reused the installed apps and ran the bundled Docker image with pulling and networking disabled. Windows Sandbox opened its desktop offline after falling back to Classic Windows Sandbox. Explorer launched Greenshot at sign-in, and Print Screen opened region capture. T3 returned HTTP 200 on loopback with the service task set to `Highest` and `localEnvironmentEnabled` set to `false`. The online pass installed and ran Codex 0.180.0 and OpenCode 2.6.7. BitLocker was outside this run.

The PostgreSQL-only retest restored the `8GB ram and password set` checkpoint and installed PostgreSQL 18.7 offline. The service ran, `psql` resolved through the single user PATH entry, and an authenticated localhost query returned `1`. The retest reused the credential saved before setup.

On Windows 11 24H2 Sandbox, a desktop run installed all 20 selected apps without requiring a restart. The run completed Git name, email, and version checks. The live inventory confirmed .NET SDK 10.0.405, Desktop Runtime 10.0.16, HandBrake 1.12.0, and a running T3 Code service. Chrome was the default browser after confirmation in Windows Settings.

## 1. Make the desktop app work

- The first WPF window opens and uses the runner's read-only preview. Verified the compiled preview and window startup on the disconnected, configured Enterprise VM. The executable embeds the administrator manifest.
- The app supports component selection, **Apply and verify**, a current-step status, and a notice when Windows needs to restart. On reopening, it restores the last applied selection and the runner checks what is already installed. On the configured offline Enterprise VM, the compiled app's runner connection verified WSL, booted Ubuntu, and ran the local Docker image. A simulated pending reboot blocked dependent steps, and a simulated unavailable Docker engine produced first-run guidance.
- The app shows staged changes and offers **Restart now** or **Later**. Setup that needs WSL waits until after WSL's reboot. Verify that a plan with multiple eligible restart-required actions uses one reboot once the recipe includes those actions.
- Automatic resume and detailed progress are implemented and accepted on the offline Enterprise VM. The app saves the plan and results and resumes pending work after reboot at the same user's next sign-in. A simulated missing Docker payload paused Docker while WSL and Ubuntu verification continued. The UI shows overall progress, action states, installer exit codes, and retry guidance.
- Focused regression checks exercised Pause, Resume, editing a paused plan, and Skip. A native Git command completed while the separate control pipe was open. Recovery probes covered finishing interrupted Python configuration without reinstalling its runtime and reusing a working standalone OpenCode CLI when npm discovery fails.
- The configuration preview and opt-in controls are implemented for the settings in [Project decisions](DECISIONS.md). Validate the settings on the offline VM. Chrome and device encryption use Windows Settings. The BitLocker workflow applies the documented local startup policy before interactive password setup.
- On the offline VM, Git for Windows 2.56.1.windows.2 installed from the bundle and its global identity and the effective Windows PowerShell policy were verified in the guest. The VM also reported UAC set to Never notify and the OS drive fully encrypted with BitLocker protection on.
- The WPF BitLocker wizard is implemented and tested on the offline Windows 11 Enterprise VM (`nav-win-pilot`). The Release build passed with zero warnings and errors. The scripts parsed and both mocked setup branches passed. Separate clean guest baselines were used for each live setup path, with an empty disposable `E:` NTFS recovery drive. The BitLocker-only runner applied and verified all six startup policy values (`gpupdate` exit code 0). The live app opened the wizard after Apply and verify, showed the verified-policy notice, initial status, setup choices and restart guidance, and disabled setup controls after success. Both password fields are masked PasswordBox controls. A compiled-wizard integration probe rejected mismatched entries, displayed the matching-password message, left `SetupSubmitted` false and made no drive changes. A manual visual check of the mismatch message remains pending.
  - Recovery backup: both the script-based and interactive wizard tests saved one matching recovery file on `E:` while the OS drive was fully decrypted, before encryption began. Exactly `Password` and `RecoveryPassword` protectors were configured. The startup password unlocked the preboot prompt, Windows booted, encryption reached 100% and protection was On. Repeat Apply and verify reported Completed with the same protector IDs and matching backup.
  - Password only: both the script-based and interactive wizard tests configured only `Password` and created no recovery file. The preboot password unlock and Windows boot succeeded, encryption reached 100% and protection was On. Repeat Apply and verify reported Completed and the script-based test verified the protector ID was unchanged.
  - While encryption is in progress after a restart, the preview can temporarily report that the existing protectors require manual review. Repeat Apply and verify after encryption completes. Both verified guest states were preserved as checkpoints.
- Test the app on the same disconnected Enterprise VM. From a clean checkpoint, complete one install, apply the setting, and resume after reboot. Run it again to verify that it reuses installed apps and preserves existing data.

## 2. Add the rest of the recipe

- The app exposes the full package catalog from [Project decisions](DECISIONS.md). The expanded pilot above records installation and repeat-run results.
- Check the existing-install and settings-conflict cases that matter for each item. Include supported upgrades, PostgreSQL with existing data, T3 Code's service, Sandbox availability, and Print Screen already assigned to another app.
- The [bundle builder](Build-OfflineBundle.ps1) verifies staged installers against the manifest and copies them into a portable folder.

### Offline Python installation under one minute

The bundled Python 3.15.3 installer took about 18 minutes in Windows Sandbox on 24H2. It succeeded, but Windows Installer spent roughly two minutes verifying the signature of each of the nine MSI components.

The recipe now uses [Python Install Manager with an offline source](https://docs.python.org/3/using/windows.html#offline-installs) for fresh installs. The bundle pins the manager, official 3.15.3 x64 runtime ZIP, and release manifest. Windows verifies the manager's MSIX signature during registration.

A fresh install and verification took **15.2 seconds** in disconnected Windows Sandbox on Windows 11 24H2 (build 26100). `python` reported 3.15.3, `pip` resolved from the manager's shortcuts, and a newly created virtual environment ran its own pip. Reapplying reused the installed runtime.

## 3. Expand compatibility and publish

- Once the app works on the Enterprise baseline, choose which additional Windows 11 editions and builds to test.
- Publish the recipe and builder with usage instructions and a list of the editions and packages that passed. A public prebuilt bundle remains a separate distribution decision.
