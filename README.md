# nav-win

**Windows, ready from day zero.**

nav-win is Navid Esmaeilzadeh’s personal recipe for a Windows developer and power-user workstation. It defines which apps to install, how to configure them, and which Windows defaults make the machine ready to use. Users can start with the recommended choices, skip apps, and add their own preferences.

## What it will do

1. **Build the package on a connected machine.** Choose what to carry, acquire official installers and their dependencies, and add any local files such as fonts.
2. **Run the package after signing in to Windows.** Open the wizard manually and choose which bundled apps and settings to apply.
3. **Finish offline.** Install from local files, apply system and account preferences, and resume provisioning after any required restart.

The package can be carried on a USB drive or copied locally. If you want a debloated Windows install, we recommend preparing the machine with [WinUtil’s Win11 Creator](https://winutil.christitus.com/guides/win11creator/) and running nav-win after you sign in. Stock Windows is also supported.

The initial validation target is **Windows 11 26H2 Pro and Enterprise**. Compatibility with older Windows 11 and Windows 10 Pro and Enterprise builds is a separate goal for the standalone wizard. Specific builds and supported app versions still need to be tested.

See [Project decisions](DECISIONS.md) for scope, architecture, and the proposed app catalog, and [Roadmap](ROADMAP.md) for milestones and acceptance criteria.
