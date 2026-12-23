# Project decisions

## Product scope

- **The recipe is the product.** nav-win packages an opinionated starting point for developers and power users and lets users customize it.
- **Provision after sign-in.** Users run nav-win on an existing Windows installation. ISO generation, Windows Setup, account creation, and debloating are outside the product scope. Windows Update, Defender, Secure Boot, and ordinary activation behavior remain in place.
- **Provision one local administrator.** The offline target has one user, signed in with their own administrator account. Apply all per-user settings and installs to that account.
- **Prepare online, provision offline.** Everything selected for an offline run must already be in the package or available as a compatible Windows component. The builder should surface missing payloads before export. Codex CLI and OpenCode CLI are optional online installs, using OpenAI's standalone PowerShell installer and npm respectively. Cloud authentication and hosted AI inference can be set up separately.
- **Release the recipe and builder first.** A public prebuilt bundle is a separate distribution decision. For local builds, acquire installers from official sources or let users supply them. Use terms still apply. Any public binary bundle needs clearance for its exact contents.
- **Use stock Windows as the baseline.** Recommend WinUtil’s Win11 Creator for users who want debloating before provisioning. Review WinUtil’s install recipes as a possible source of reusable metadata and flags. Offline execution should be able to launch verified local installers directly.

## Technical direction

- **Build the desktop app first.** Use our Windows 11 26H2 Enterprise x64 VM and the staged installers for the first working app. Add bundle creation and test more Windows editions once the app works on that baseline.
- **C# and WPF for the wizard.** Target the .NET Framework runtime included with Windows 11 so the offline target can open nav-win without a separate runtime installer. The window uses the PowerShell runner's JSON preview to share the CLI's detection and planning rules.
- **Use manifests for the catalog.** Record package versions, official sources, hashes, prerequisites, silent arguments, install scope, detection rules, and reboot behavior. JSON is the starting choice.
- **Elevate at launch.** Set `requireAdministrator` in the desktop app manifest so Windows handles elevation when the user opens nav-win. Use PowerShell where Windows provides suitable cmdlets.
- **Keep the artifact portable.** Provide one bundle with a single wizard entry point. Whether it is delivered as an archive or a self-extracting package is open.

## Provisioning on existing machines

- **Detect before installing.** Show the installed version, architecture, and install scope where relevant. Reuse compatible installations by default. Offer an explicit upgrade when an older installation is already usable and the bundle contains a supported upgrade. Skip automatic downgrades and flag ambiguous installations for review.
- **Suggest overrides for conflicting settings.** Show the current and proposed values before applying changes. Apply selected defaults to unset settings and preserve existing values unless the user accepts the suggested override. Show organization-enforced settings as blocked. Apply changes to the intended machine or user scope.
- **Continue independent work.** If an item fails or is blocked, pause its dependents and continue other selected work. Show what succeeded, what needs a reboot, and what the user can retry. Preserve existing app data, including WSL distributions and PostgreSQL databases.
- **Group restart-required changes.** Finish all eligible selected work before requesting a restart. Restart only after the user approves, and explain a further restart if a prerequisite prevented staging that work earlier.
- **Resume from saved progress.** Persist the selected plan and per-step results locally. Relaunch nav-win at the same user's next sign-in after a requested reboot, verify completed work, and continue unfinished steps. If the bundle is unavailable, pause affected steps and prompt the user to reconnect or locate it.
- **Show actionable progress.** Display overall progress, the current action, and per-step states. Show the package or setting involved, installer exit codes, failure details, and required user actions. Use an indeterminate indicator when an installer cannot report measurable progress.

## Initial app catalog

The full catalog is the target inventory. Individual entries need offline validation before being marked supported.

| Area | Packages |
|---|---|
| Development and runtimes | Git, Visual Studio Code, Python 3.15.3 (Windows x64), Node.js, Oracle JDK 24.0.2 (Windows x64), PostgreSQL for Windows |
| Virtualization and containers | WSL 2, Ubuntu as the initial WSL distro, Docker Desktop, Windows Sandbox where supported |
| AI tools | Codex CLI, OpenCode CLI, T3 Code |
| Browsers and editors | Google Chrome, Mozilla Firefox, Notepad++ |
| Screenshots and media | Greenshot, OBS Studio, HandBrake, K-Lite Codec Pack Standard |
| Search, disk, and downloads | Everything, WizTree, AB Download Manager |
| Remote access and file transfer | RustDesk, LocalSend, PuTTY, WinSCP |

## Recipe preferences

- **Development:** Git name and email, WSL distro and Linux username, and VS Code settings and local extension packages. The PostgreSQL installation step adds its detected `bin` directory to the current user's `PATH` automatically.
- **Desktop:** Chrome as an optional initial browser default with user control, and user-supplied font files. The Greenshot installation step enables startup at sign-in and assigns Print Screen to region capture.
- **T3 Code:** Always install the desktop app and shell command, enable the background user service with `t3 up --lan`, and allow incoming local-subnet connections through Windows Firewall. The desktop app uses the service, and remote clients pair with a code.
- **Windows features:** Offer Sandbox when supported. Keep TPM available for other Windows features. Offer control over automatic device encryption. For opt-in BitLocker, use a password as the only regular drive-unlock method, with no TPM-based protector. Offer a recovery password backup for emergency access and an explicit option to skip creating one when policy allows.
- **Advanced options:** Offer UAC Never notify and unrestricted PowerShell scripts as explicit choices. Provisioning itself should work with standard UAC and PowerShell settings.
- **Reusable profiles:** Save app choices and user preferences. Keep passwords, tokens, and recovery keys out of exported profiles.

## BitLocker operating-system drive recipe

Use this sequence for the opt-in setup on an unencrypted Windows 10 or 11 operating-system drive. On an unmanaged PC, nav-win applies and verifies the local startup policy before opening interactive password setup. If the drive is already encrypted or has existing protectors, report its state for review before making changes.

1. Under **Computer Configuration → Administrative Templates → Windows Components → BitLocker Drive Encryption → Operating System Drives**, enable **Require additional authentication at startup** and check **Allow BitLocker without a compatible TPM**. Set all four TPM options to **Allow** (TPM, startup PIN, startup key, and startup key with PIN). This is the configuration used to avoid the previously observed policy error `0x8031005B`. The recipe adds no TPM-based protector.
2. Leave **Configure use of passwords for operating system drives** at **Not Configured** by default. Enable it if a minimum password length needs to be enforced. Enable the preboot keyboard input policy for slates only if the device requires it and preboot input has been verified.
3. Refresh policy from an elevated shell with `gpupdate /force`.
4. Collect and confirm the startup password in the wizard, then configure the detected operating-system drive.
5. If the user chooses a recovery password, add it and save it to a separate local drive before enabling encryption. The password-only option is available when recovery is optional under the effective policy. Keep passwords out of saved plans, logs, and exports.
6. Start encryption with `manage-bde -on C: -UsedSpaceOnly`. Used Space Only is the recipe for a clean drive. Surface full-drive encryption for review if the drive previously held sensitive data, since deleted data can remain in free space.
7. On the test VM, verify that the startup password unlocks the drive after reboot, that protection is active, and that the configured protectors match the selected mode.

References: [BitLocker policy settings](https://learn.microsoft.com/en-us/windows/security/operating-system-security/data-protection/bitlocker/configure), [BitLocker operations guide](https://learn.microsoft.com/windows/security/operating-system-security/data-protection/bitlocker/operations-guide), [manage-bde on](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/manage-bde-on).
