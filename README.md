# WallpaperMachine for x86_64

[Tiếng Việt](README.vi.md) · English

WallpaperMachine brings live scene, video, and web wallpapers from Wallpaper Engine to macOS. This community build is based on [MMFoundation’s WallpaperMachine 1.17.0](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0).

**[Download WallpaperMachine 0.1.0 for x86_64](https://github.com/xnpty/WallpaperMachine/releases/download/v0.1.0/WallpaperMachine-0.1.0-x86_64.dmg)** · [Release notes and SHA-256](https://github.com/xnpty/WallpaperMachine/releases/tag/v0.1.0)

## Compatibility

| Hardware | What to install |
| --- | --- |
| Intel x86_64 | This build requires **macOS 26 Tahoe**. App startup and SteamCMD installation were verified on Intel. |
| AMD x86_64 Hackintosh | This build requires **macOS 26 Tahoe** and working Metal graphics acceleration. AMD compatibility is unverified. |
| Apple silicon (M1 or newer) | Use the [official Apple silicon release](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0), which supports macOS 15 Sequoia and later. |

## Install

1. Open the DMG and drag **WallpaperMachine** into **Applications**.
2. Launch WallpaperMachine from Applications. This build is signed locally and has not been notarized by Apple. If macOS blocks the first launch, see [Apple’s guidance](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac).
3. To download wallpapers from Steam Workshop, follow the app’s setup prompts and sign in with a Steam account that owns Wallpaper Engine. This build fixes SteamCMD’s `Bad CPU type in executable` error on x86_64.

Download future x86_64 builds from [this fork’s Releases page](https://github.com/xnpty/WallpaperMachine/releases). In-app updates are disabled for this build.

## What you can do

- Browse Steam Workshop without signing in or import your own videos and images.
- Play scene, video, and web wallpapers. Compatibility varies by wallpaper, and scene wallpapers need shared resources from a Wallpaper Engine installation you own.
- See the [original feature guide](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md#the-app) for details on displays, playlists, and more.

![WallpaperMachine’s library and wallpaper inspector in dark mode, from the original project](https://github.com/user-attachments/assets/9526d41a-4764-4df9-a678-22d75982a7fd)

## Source and credits

The [x86_64 build guide](https://github.com/xnpty/WallpaperMachine/blob/v0.1.0/docs/intel-build.md) explains how to rebuild this release. The DMG’s **Source** folder contains the corresponding source, dependencies, build instructions, and licenses.

WallpaperMachine is developed by [MMFoundation and its contributors](https://github.com/MMFoundation/WallpaperMachine). The app remains under [GNU GPL v3 only](LICENSE). Third-party components keep their own licenses. See [LICENSING.md](LICENSING.md) and the [original project’s acknowledgments](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md).

[Project documentation](docs/README.md)

<a name="upstream-supporters"></a>

<details>
<summary>Upstream supporters</summary>

<!-- supporters:start: written by scripts/update_sponsors.py from the website's thank-you wall; edits here are overwritten -->
<p align="center">
  <a href="https://www.wallpapermachine.app/#sponsors"><img src="https://www.wallpapermachine.app/sponsors/wall?v=830aa3344e7e" width="100%" alt="WallpaperMachine Priority Support members: xwei12, umitsurumi, ReinforceZwei, hahagei2580, 你识认我, Yanami, LettuceWeng, Slikk878, 我懶得想, ZhuLegend, Muchacho Lindo, pardo, backtosq1. 13 Priority Support members on the wall. 7 more stay private."></a>
</p>
<!-- supporters:end -->

</details>
