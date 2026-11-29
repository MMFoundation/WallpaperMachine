# WallpaperMachine 0.1.0 for x86_64

This community build targets `x86_64` hardware running macOS 26 Tahoe.
It was tested on Intel. Compatibility on AMD Hackintosh depends on the
system's Metal support and has yet to be verified. The build is based on
[upstream v1.17.0](https://github.com/MMFoundation/WallpaperMachine/tree/v1.17.0)
at `25953cc1082938af11b6a04fe2ce30ddc4e38f33`.

Get `WallpaperMachine-0.1.0-x86_64.dmg` from the fork's
[x86_64 release](https://github.com/xnpty/WallpaperMachine/releases/tag/v0.1.0).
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
The build script uses [the fork's Xcode build settings](../Packaging/x86_64.xcconfig)
to set the architecture, set the version to 0.1.0 and disable automatic updates.
The upstream [license](../LICENSE) applies to the app. Dependencies keep their
own licenses.
