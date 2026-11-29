# WallpaperMachine 1.17.0 for Intel

This community build targets Intel Macs (`x86_64`) running macOS 26 Tahoe. It is
based on [upstream v1.17.0](https://github.com/MMFoundation/WallpaperMachine/tree/v1.17.0)
at `25953cc1082938af11b6a04fe2ce30ddc4e38f33`.

Get `WallpaperMachine-1.17.0-Intel.dmg` from the fork's
[Intel release](https://github.com/xnpty/WallpaperMachine/releases/tag/v1.17.0-intel.1).
Open the image and drag WallpaperMachine to Applications. This build is signed
locally. See [Apple's first launch guidance](https://support.apple.com/102445)
for an app that hasn't been notarized.

SteamCMD, archive tools and signature checks use the machine's native
architecture. WallpaperMachine downloads SteamCMD directly from Valve.
Workshop downloads that require authentication still need a Steam account that
owns Wallpaper Engine. The upstream application update feed is disabled in
this build because it carries Apple silicon packages.

The DMG's `Source` folder contains a corresponding source archive with the
exact patch, dependency sources and notices, and Intel build and packaging
scripts. Extract the archive and follow its `BUILD.txt` on an Intel Mac with
Xcode 26, its Metal toolchain and the documented MacPorts dependencies.
The upstream [license](../LICENSE) applies to the app. Dependencies keep their
own licenses.
