# Project decisions

## Product scope

- **The recipe is the product.** nav-win packages an opinionated starting point for developers and power users and lets users customize it.
- **Provision after sign-in.** Users run nav-win on an existing Windows installation. ISO generation, Windows Setup, account creation, and debloating are outside the product scope. Windows Update, Defender, Secure Boot, and ordinary activation behavior remain in place.
- **Provision one local administrator.** The offline target has one user, signed in with their own administrator account. Apply all per-user settings and installs to that account.
- **Prepare online, provision offline.** Everything selected for an offline run must already be in the package or available as a compatible Windows component. The builder should surface missing payloads before export. Cloud authentication, hosted AI inference, and similar connected features can be set up separately.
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
- **Resume from saved progress.** Persist the selected plan and results locally. After a restart or interruption, verify the current state before retrying unfinished steps so completed work is reused. If the bundle is unavailable, pause any steps that require it and prompt the user to reconnect or locate it.

## Initial app catalog

The full catalog is the target inventory. Individual entries need offline validation before being marked supported.

| Area | Packages |
|---|---|
| Development and runtimes | Git, Visual Studio Code, Python, Node.js, Eclipse Temurin, PostgreSQL for Windows |
| Virtualization and containers | WSL 2, Ubuntu as the initial WSL distro, Docker Desktop, Windows Sandbox where supported |
| AI tools | Codex CLI, OpenCode CLI, T3 Code |
| Browsers and editors | Google Chrome, Mozilla Firefox, Notepad++ |
| Screenshots and media | Greenshot, OBS Studio, HandBrake, K-Lite Codec Pack Standard |
| Search, disk, and downloads | Everything, WizTree, AB Download Manager |
| Remote access and file transfer | RustDesk, LocalSend, PuTTY, WinSCP |

## Recipe preferences

- **Development:** Git name and email, WSL distro and Linux username, VS Code settings and local extension packages, and PostgreSQL’s installed `bin` directory on `PATH`.
- **Desktop:** Windows appearance and theme, Chrome as an optional initial browser default with user control, Greenshot configured for region capture on Print Screen, and user-supplied font files.
- **T3 Code:** Run its background user service and use the desktop app as the client. Prefer local-only access for the local setup. Validate both the service and desktop attachment on the chosen release.
- **Windows features:** Offer Sandbox when supported. Keep TPM available. Offer control over automatic device encryption and let users opt into BitLocker with recovery-key backup.
- **Advanced options:** Offer UAC Never notify and unrestricted PowerShell scripts as explicit choices. Provisioning itself should work with standard UAC and PowerShell settings.
- **Reusable profiles:** Save app choices and user preferences. Keep passwords, tokens, and recovery keys out of exported profiles.
