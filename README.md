<p align="center">
  <img src="docs/images/nav-win-icon.png" width="76" height="76" alt="nav-win app icon">
</p>

<h1 align="center">nav-win</h1>

<p align="center"><strong>Your Windows workstation, on a USB drive.</strong></p>

<p align="center">
  <a href="https://navidesma.com/projects/nav-win">Project page</a>
  ·
  <a href="https://navidesma.com/fa/projects/nav-win" lang="fa" dir="rtl">صفحهٔ پروژه به فارسی</a>
</p>

<p align="center">
  <img src="docs/images/nav-win-hero.svg" width="640" alt="A blue USB drive marked with the Windows, Git, Ubuntu, and Docker logos">
</p>

nav-win is Navid Esmaeilzadeh’s highly opinionated recipe for setting up a Windows PC. It spells out which apps he installs on a workstation for development and power use, how he configures them, and which Windows defaults he prefers to change. Every app is optional, and the settings are yours to review.

Large downloads such as WSL, Ubuntu, and Docker Desktop can take a long time or fail midway. nav-win moves those downloads to a connected machine before setup day. Carry the finished bundle on a USB drive, open the desktop wizard as soon as you sign in to Windows, and use the local installers even with the internet disconnected.

## What nav-win configures

![The nav-win recipe sets UAC to Never notify and Windows PowerShell to Bypass by default. When you select T3 Code, it sets up the desktop client, CLI, background service, and local network access.](docs/images/workstation-recipe.svg)

### Selected by default

These are Navid’s defaults for a personal workstation. Review the current and proposed settings in **Configuration** and clear any changes you want to skip before clicking **Apply and verify**.

| Setting | What the recipe does |
| --- | --- |
| **UAC notifications** | Sets administrator elevation prompts to **Never notify**. Administrators can elevate without a consent prompt. The wizard asks for review on domain-joined PCs if the setting would need to change. [Microsoft’s UAC settings reference](https://learn.microsoft.com/en-us/windows/security/application-security/application-control/user-account-control/settings-and-configuration) |
| **Windows PowerShell** | Sets the machine-wide execution policy to **Bypass**. When effective, this removes execution-policy blocks and prompts for scripts. The wizard shows the machine default and the effective setting for your account. Group Policy and per-user settings can take precedence. [Microsoft’s execution policy reference](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-5.1) |
| **Chrome** | Offers Chrome as the default browser. Choose or confirm it in Windows Settings when prompted. |
| **Windows Sandbox** | Enables the feature on supported machines. Restart if Windows requests it. |

### Configured with your app choices

- **T3 Code** gets an offline setup for the desktop client and `t3` command, plus a running background service. The recipe points the desktop client at that service and configures a Windows Firewall rule for the local subnet. It reuses compatible installs and asks for review if the service task is disabled, belongs to another T3 home, or uses a custom host binding.
- **Greenshot** starts at sign-in and takes over **Print Screen** for region capture. The wizard flags a shortcut already in use so you can resolve the conflict.
- **Git** can use a name and email you enter in the wizard. Preview shows your current global identity before applying any changes.
- **PostgreSQL** runs after other provisioning steps and any required restart. Complete its installer and choose a database password. nav-win adds the detected `bin` folder to your user `PATH` when needed.
- Choosing **Ubuntu** or **Docker Desktop** adds WSL 2 to the plan. The runner reuses an existing Ubuntu distribution it can identify and checks a running Docker engine with a bundled Hello World image.
- **Vazirmatn and custom fonts** are installed for all users from the bundle’s `fonts` folder. Matching fonts are reused, and conflicts are reported.

### Optional settings and profiles

Choose **Review automatic device encryption** to open the Windows Settings page. Choose **BitLocker** separately on a supported, clean, unmanaged OS drive to configure startup with a password. The wizard can save a recovery password to a separate drive before starting encryption. Existing protectors or organization-managed settings may require review. [BitLocker setup in nav-win](docs/using-nav-win.md#review-the-recipe-settings)

Export a profile to bring app choices and settings to your next PC. Enter passwords and recovery information in the relevant setup windows. [Setup guide](docs/using-nav-win.md)

## What goes into the workstation

![Blue vector icons for the 27 apps and features in the nav-win catalog, grouped by role](docs/images/app-catalog.svg)

- Git, VS Code, Python, Node.js, Oracle JDK, and PostgreSQL for **development**.
- WSL 2, Ubuntu, Docker Desktop, and Windows Sandbox for **Linux, containers, and isolated environments**.
- T3 Code for **AI development**, with optional online installs for Codex CLI and OpenCode CLI.
- **Everyday tools** include Chrome, Firefox, Notepad++, Everything, WizTree, AB Download Manager, Greenshot, OBS Studio, HandBrake, K-Lite Codec Pack, RustDesk, LocalSend, PuTTY, and WinSCP.

## Build it and take it with you

1. **Prepare Windows.** For a clean Windows 11 installation, we strongly recommend Chris Titus Tech’s **WinUtil Win11 Creator** with an official Microsoft ISO. A stock Windows installation also works. Run nav-win after signing in. [WinUtil guide](https://winutil.christitus.com/guides/win11creator/)
2. **Build your bundle.** On a connected Windows machine, download the packages listed in the manifest, stage them in the repository’s `pilot-x64` folder, and run the builder. It verifies the files and creates a portable folder. [Build guide](docs/building.md)
3. **Run it from USB.** Copy the full `dist/nav-win` folder to a USB drive. On the target PC, open `nav-win.exe`, choose your apps and settings, then click **Apply and verify**. Keep the bundle available at the same path if Windows needs a restart. [Setup guide](docs/using-nav-win.md)

The target is **Windows 11 Pro or Enterprise, x64, 24H2 or later**. The offline pilot was verified on Windows 11 26H2 Enterprise x64. WSL, Docker Desktop, and Sandbox depend on supported hardware and Windows features. Codex CLI and OpenCode CLI need an internet connection during setup.

## The setup wizard

### Choose apps

![The app picker with Git, Node.js, and Codex CLI selected](docs/screenshots/apps.png)

### Configuration

![Git identity fields, Windows settings, and profile import and export buttons](docs/screenshots/configuration.png)

### Installation and verification

![Installation progress with Git running and Codex and Node.js queued](docs/screenshots/installation.png)

## Make it yours

Save your selections as a profile to bring the same setup to another PC. For deeper changes, fork the repo or give a coding agent your local checkout along with your must-have apps, unwanted apps, and preferred Windows settings. Ask it to read the [package manifest](pilot/packages.json), [recipe decisions](DECISIONS.md), and [setup guide](docs/using-nav-win.md#personalize-the-recipe) before changing the recipe.

## License and distribution

nav-win’s source code and documentation are available under the [MIT License](LICENSE). Third-party installers, container images, and fonts have their own terms, including the [SIL Open Font License for Vazirmatn](fonts/OFL.txt). Because redistribution rights vary across those components, the project provides the recipe and builder for you to assemble your own bundle locally.

See the [roadmap and test results](ROADMAP.md) for verified scenarios and current limitations.
