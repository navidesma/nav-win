# Roadmap

## Completed offline pilot

On the disconnected Windows 11 26H2 Enterprise x64 VM, the runner installed WSL 3.0.5, stopped for a real reboot, then installed Ubuntu 26.04.1 and Docker Desktop 4.103.0 from local files. A repeat run reused the existing installs and preserved Ubuntu's test file. Docker ran the local Hello World image with pulling and networking disabled. A separate missing-Ubuntu-payload test verified that Docker detection continued.

The pilot ran on build 26300.9974 with Hyper-V nested virtualization and 8 GB of guest startup RAM for Docker. Docker Engine 29.10.2 was tested after the user accepted Docker Desktop's first-run agreement.

## 1. Make the desktop app work

- The first WPF window opens and uses the runner's read-only preview. Verified the compiled preview and window startup on the disconnected, configured Enterprise VM. The executable embeds the administrator manifest.
- The app supports component selection, **Apply and verify**, a current-step status, and a notice when Windows needs to restart. On reopening, it restores the last applied selection and the runner checks what is already installed. On the configured offline Enterprise VM, the compiled app's runner connection verified WSL, booted Ubuntu, and ran the local Docker image. A simulated pending reboot blocked dependent steps, and a simulated unavailable Docker engine produced first-run guidance.
- The app shows staged changes and offers **Restart now** or **Later**. Setup that needs WSL waits until after WSL's reboot. Verify that a plan with multiple eligible restart-required actions uses one reboot once the recipe includes those actions.
- Automatic resume and detailed progress are implemented and accepted on the offline Enterprise VM. The app saves the plan and results and resumes pending work after reboot at the same user's next sign-in. A simulated missing Docker payload paused Docker while WSL and Ubuntu verification continued. The UI shows overall progress, action states, installer exit codes, and retry guidance.
- The configuration preview and opt-in controls are implemented for the settings in [Project decisions](DECISIONS.md). Validate the settings on the offline VM. Chrome and device encryption use Windows Settings. The BitLocker workflow applies the documented local startup policy before interactive password setup.
- On the offline VM, Git for Windows 2.56.1.windows.2 installed from the bundle and its global identity and the effective Windows PowerShell policy were verified in the guest. The VM also reported UAC set to Never notify and the OS drive fully encrypted with BitLocker protection on.
- Move the full BitLocker setup into the WPF wizard. Apply and verify the startup policy, collect and confirm the startup password through masked fields, offer the recovery backup or password-only choice, and show encryption status and restart guidance in the same window. Keep passwords out of saved plans, logs, and exported profiles. Verify both setup paths and startup unlock on the offline VM.
- Test the app on the same disconnected Enterprise VM. From a clean checkpoint, complete one install, apply the setting, and resume after reboot. Run it again to verify that it reuses installed apps and preserves existing data.

## 2. Add the rest of the recipe

- Add the apps and settings from [Project decisions](DECISIONS.md) to the working app. Verify each local installer or configuration change as it is added.
- Check the existing-install and settings-conflict cases that matter for each item. Include supported upgrades, PostgreSQL with existing data, T3 Code's service, Sandbox availability, and Print Screen already assigned to another app.
- Add the bundle creator so users can collect verified installers on a connected PC and take the complete package offline.

## 3. Expand compatibility and publish

- Once the app works on the Enterprise baseline, choose which additional Windows 11 editions and builds to test.
- Publish the recipe and builder with usage instructions and a list of the editions and packages that passed. A public prebuilt bundle remains a separate distribution decision.
