# Roadmap

## Completed offline pilot

On the disconnected Windows 11 26H2 Enterprise x64 VM, the runner installed WSL 3.0.5, stopped for a real reboot, then installed Ubuntu 26.04.1 and Docker Desktop 4.103.0 from local files. A repeat run reused the existing installs and preserved Ubuntu's test file. Docker ran the local Hello World image with pulling and networking disabled. A separate missing-Ubuntu-payload test verified that Docker detection continued.

The pilot ran on build 26300.9974 with Hyper-V nested virtualization and 8 GB of guest startup RAM for Docker. Docker Engine 29.10.2 was tested after the user accepted Docker Desktop's first-run agreement.

## 1. Make the desktop app work

- The first WPF window opens and uses the runner's read-only preview. Verified the compiled preview and window startup on the disconnected, configured Enterprise VM. The executable embeds the administrator manifest.
- The app supports component selection, **Apply and verify**, a current-step status, and a notice when Windows needs to restart. On reopening, it restores the last applied selection and the runner checks what is already installed. On the configured offline Enterprise VM, the compiled app's runner connection verified WSL, booted Ubuntu, and ran the local Docker image. A simulated pending reboot blocked dependent steps, and a simulated unavailable Docker engine produced first-run guidance.
- Finish all selected actions that can safely run before reboot. Show which changes are staged and offer **Restart now** or **Later**. Verify that a plan with multiple eligible restart-required actions uses one reboot. Explain any later reboot required by work that could only start afterward.
- Save the plan and results before restarting. Relaunch at the same user's next sign-in, recheck the machine, and continue pending work automatically. Test that completed steps are reused and a missing bundle pauses only affected work.
- Add an overall progress bar and a status for each action, including queued, installing, configuring, verifying, completed, skipped, awaiting restart, awaiting user action, and failed. Show the current operation and make installer results, exit codes, and retry guidance available in the window. Use indeterminate progress for installers that do not report a percentage.
- Add one recipe setting, such as Windows appearance. Preview the proposed change and let the user keep their existing choice.
- Test the app on the same disconnected Enterprise VM. From a clean checkpoint, complete one install, apply the setting, and resume after reboot. Run it again to verify that it reuses installed apps and preserves existing data.

## 2. Add the rest of the recipe

- Add the apps and settings from [Project decisions](DECISIONS.md) to the working app. Verify each local installer or configuration change as it is added.
- Check the existing-install and settings-conflict cases that matter for each item. Include supported upgrades, PostgreSQL with existing data, T3 Code's service, Sandbox availability, and Print Screen already assigned to another app.
- Add the bundle creator so users can collect verified installers on a connected PC and take the complete package offline.

## 3. Expand compatibility and publish

- Once the app works on the Enterprise baseline, choose which additional Windows 11 editions and builds to test.
- Publish the recipe and builder with usage instructions and a list of the editions and packages that passed. A public prebuilt bundle remains a separate distribution decision.
