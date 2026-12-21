# Roadmap

## 1. Validate the offline install paths

- Test on stock Windows 11 26H2 Pro and Enterprise. Record the Windows build, architecture, package versions, and results.
- Start with WSL 2 and Ubuntu, Docker Desktop, Windows Sandbox, and T3 Code. Check local installer requirements, install order, virtualization, account scope, reboots, and first launch. Include PostgreSQL installation and verify that a new terminal can find its client tools on `PATH`.
- Confirm which other installers are genuinely self-contained. Record any dependency, separate license, or first-use network requirement the wizard needs to report.
- Check detection and supported upgrade paths on machines with existing apps. Include WSL with an existing Ubuntu distribution, PostgreSQL with an existing service and data, and a Print Screen binding already claimed by another app. Record how each case can be handled without losing data or changing settings without consent.

**Pilot results, 2026-12-21.** On a disconnected Windows 11 26H2 Enterprise x64 guest (build 26300.9974, Hyper-V with nested virtualization), WSL 3.0.5 installed from its MSI and Virtual Machine Platform required a guest restart. Ubuntu 26.04.1 installed from the local `.wsl` file, booted under WSL 2, and retained a test file when the existing distribution was stopped and reused. PowerShell Direct was temporarily unavailable during the guest restart.

Docker Desktop 4.103.0 installed per-user from its local installer with the WSL 2 backend selected and 8 GB of guest RAM. The user completed first-run agreement acceptance in the guest. Docker Engine 29.10.2 loaded the local Hello World archive and ran it successfully with `--pull=never --network=none` while the guest network adapter was disconnected. Windows 11 Pro and the WSL upgrade path still need validation.

## 2. Build the first end-to-end flow

- Start with a PowerShell pilot runner for the tested WSL, Ubuntu, and Docker packages. Inspect the machine before applying changes, verify local files, and rerun after reboot with the same Windows account. Use the runner to validate the workflow before adding the builder and WPF wizard.
- Export a portable package with a small representative catalog, a WPF launcher, and verified local installers.
- Let users select and skip apps, apply one machine-scoped change and one user-scoped setting, and see clear progress and failures.
- Run the package offline on clean and previously configured systems. Verify that compatible installs are reused, supported upgrades are offered, and settings conflicts are shown with a suggested override. Exercise unsupported features, missing installers, and cancelled elevation. Verify that independent work continues when a prerequisite blocks its dependents.
- Resume after a real reboot and verify that completed steps are detected and skipped apps stay uninstalled. Test removing and reconnecting the bundle during recovery.

The pilot runner was exercised on the disconnected, previously configured Enterprise VM. It reused the installed components, preserved the Ubuntu test file, and ran the local Docker image. A missing Ubuntu payload was simulated and Docker detection continued. Simulated boot markers verified the restart gate and state reconciliation. A clean runner install across a real reboot still needs to be tested.

## 3. Complete the recipe

- Add the remaining catalog and preferences from [Project decisions](DECISIONS.md).
- Add reusable profiles, VS Code extensions, user fonts, and useful failure logs.
- Extend the mixed-state checks to the remaining catalog and preferences as each is added.

## 4. Publish and expand tested compatibility

- Publish the builder, recipe, and a tested compatibility matrix. Document how to prepare a bundle and run it offline.
- Evaluate older Windows 11 and Windows 10 Pro and Enterprise builds for the standalone wizard. List support by tested build and package.
- Revisit a public prebuilt package separately if it becomes worthwhile.

## First release acceptance

On each supported Windows 11 edition, a user can build a package on one machine and launch it after sign-in on both a clean and a previously configured target with networking disconnected. The wizard installs selected packages, reuses compatible installations unless the user chooses an offered upgrade, and suggests overrides for existing settings that conflict with the recipe. A blocked item pauses its dependents while independent work continues. The wizard applies approved changes to the correct user or machine, preserves existing app data, and verifies completed steps when resuming after a reboot. Any feature requiring a later connection is identified separately from provisioning success.
