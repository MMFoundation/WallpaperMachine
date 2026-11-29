# 适用于 x86_64 的 WallpaperMachine

[English](README.md) · 简体中文 · [한국어](README.ko.md) · [Português](README.pt-BR.md)

WallpaperMachine 可以在 macOS 上播放 Wallpaper Engine 的场景、视频和网页动态壁纸。这个社区版本基于 [MMFoundation 的 WallpaperMachine 1.17.0](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0)。

**[下载 WallpaperMachine 0.1.0 x86_64 版](https://github.com/xnpty/WallpaperMachine/releases/download/v0.1.0/WallpaperMachine-0.1.0-x86_64.dmg)** · [发布说明与 SHA-256 校验和](https://github.com/xnpty/WallpaperMachine/releases/tag/v0.1.0)

## 兼容性

| 硬件 | 安装哪个版本 |
| --- | --- |
| Intel x86_64 | 此版本需要 **macOS 26 Tahoe**。已在 Intel 上验证应用启动和 SteamCMD 安装。 |
| AMD x86_64 黑苹果 | 此版本需要 **macOS 26 Tahoe** 和正常工作的 Metal 图形加速。尚未验证 AMD 兼容性。 |
| Apple 芯片（M1 或更新） | 请使用[官方 Apple 芯片版](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0)，支持 macOS 15 Sequoia 及更新版本。 |

## 安装

1. 打开 DMG，将 **WallpaperMachine** 拖到**应用程序**文件夹。
2. 从应用程序文件夹启动。此版本采用本地签名，未经 Apple 公证。如果 macOS 阻止首次启动，请参阅 [Apple 的指南](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac)。
3. 如需从 Steam 创意工坊下载壁纸，请按照应用内提示完成设置，并登录拥有 Wallpaper Engine 的 Steam 账户。此版本修复了 x86_64 上安装 SteamCMD 时的 `Bad CPU type in executable` 错误。

请从[此分支仓库的发布页面](https://github.com/xnpty/WallpaperMachine/releases)下载后续的 x86_64 版本。此版本已关闭应用内更新。

## 功能

- 无需登录即可浏览 Steam 创意工坊，也可以导入自己的视频与图片。
- 播放场景、视频和网页壁纸。兼容性因壁纸而异，场景壁纸需要你拥有的 Wallpaper Engine 安装中的共享资源。
- 关于显示器、播放列表等更多功能，请参阅[原项目的功能指南](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md#the-app)。

![原项目的 WallpaperMachine 深色界面，显示壁纸库和详情面板](https://github.com/user-attachments/assets/9526d41a-4764-4df9-a678-22d75982a7fd)

## 源代码与致谢

参阅 [x86_64 构建指南](https://github.com/xnpty/WallpaperMachine/blob/v0.1.0/docs/intel-build.md)了解如何重新构建。DMG 内的 **Source** 文件夹包含对应的源代码、依赖、构建说明与许可证。

WallpaperMachine 由 [MMFoundation 及其贡献者](https://github.com/MMFoundation/WallpaperMachine)开发。应用采用 [GNU GPL v3 only](LICENSE)，第三方组件保留各自的许可证。详见 [LICENSING.md](LICENSING.md) 和[原项目的致谢](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md)。

<details>
<summary>原项目支持者</summary>

<!-- supporters:start: written by scripts/update_sponsors.py from the website's thank-you wall; edits here are overwritten -->
<p align="center">
  <a href="https://www.wallpapermachine.app/#sponsors"><img src="https://www.wallpapermachine.app/sponsors/wall?v=830aa3344e7e" width="100%" alt="WallpaperMachine Priority Support members: xwei12, umitsurumi, ReinforceZwei, hahagei2580, 你识认我, Yanami, LettuceWeng, Slikk878, 我懶得想, ZhuLegend, Muchacho Lindo, pardo, backtosq1. 13 Priority Support members on the wall. 7 more stay private."></a>
</p>
<!-- supporters:end -->

</details>
