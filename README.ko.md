# x86_64용 WallpaperMachine

[English](README.md) · [简体中文](README.zh-CN.md) · 한국어 · [Português](README.pt-BR.md)

WallpaperMachine은 Wallpaper Engine의 장면, 동영상, 웹 라이브 배경화면을 macOS에서 재생합니다. 이 커뮤니티 빌드는 [MMFoundation의 WallpaperMachine 1.17.0](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0)을 기반으로 합니다.

**[x86_64용 WallpaperMachine 0.1.0 다운로드](https://github.com/xnpty/WallpaperMachine/releases/download/v0.1.0/WallpaperMachine-0.1.0-x86_64.dmg)** · [릴리스 노트 및 SHA-256 체크섬](https://github.com/xnpty/WallpaperMachine/releases/tag/v0.1.0)

## 호환성

| 하드웨어 | 설치할 버전 |
| --- | --- |
| Intel x86_64 | 이 빌드는 **macOS 26 Tahoe**가 필요합니다. Intel에서 앱 실행과 SteamCMD 설치를 확인했습니다. |
| AMD x86_64 해킨토시 | 이 빌드는 **macOS 26 Tahoe**와 정상적으로 작동하는 Metal 그래픽 가속이 필요합니다. AMD 호환성은 확인되지 않았습니다. |
| Apple 실리콘(M1 이상) | macOS 15 Sequoia 이상을 지원하는 [공식 Apple 실리콘 버전](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0)을 사용하세요. |

## 설치

1. DMG를 열고 **WallpaperMachine**을 **응용 프로그램** 폴더로 드래그합니다.
2. 응용 프로그램 폴더에서 WallpaperMachine을 실행합니다. 이 빌드는 로컬 서명을 사용하며 Apple의 공증을 받지 않았습니다. macOS가 첫 실행을 차단하면 [Apple 안내](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac)를 참고하세요.
3. Steam 창작마당에서 배경화면을 다운로드하려면 앱의 설정 안내를 따라 Wallpaper Engine을 소유한 Steam 계정으로 로그인합니다. 이 빌드는 x86_64에서 SteamCMD 설치 시 발생하는 `Bad CPU type in executable` 오류를 수정했습니다.

다음 x86_64 빌드는 [이 포크의 릴리스 페이지](https://github.com/xnpty/WallpaperMachine/releases)에서 받을 수 있습니다. 이 빌드에서는 앱 내 업데이트가 꺼져 있습니다.

## 주요 기능

- 로그인 없이 Steam 창작마당을 둘러보거나 자신의 동영상과 이미지를 가져올 수 있습니다.
- 장면, 동영상, 웹 배경화면을 재생할 수 있습니다. 호환성은 배경화면마다 다르며, 장면 배경화면에는 본인이 소유한 Wallpaper Engine 설치본의 공유 리소스가 필요합니다.
- 디스플레이, 재생 목록 등 자세한 내용은 [원본 프로젝트의 기능 안내](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md#the-app)를 참고하세요.

![원본 프로젝트의 다크 모드 WallpaperMachine에서 보이는 보관함과 배경화면 검사기](https://github.com/user-attachments/assets/9526d41a-4764-4df9-a678-22d75982a7fd)

## 소스와 제작진

이 릴리스를 다시 빌드하려면 [x86_64 빌드 안내](https://github.com/xnpty/WallpaperMachine/blob/v0.1.0/docs/intel-build.md)를 참고하세요. DMG의 **Source** 폴더에는 대응 소스 코드, 의존성, 빌드 방법과 라이선스가 들어 있습니다.

WallpaperMachine은 [MMFoundation과 기여자들](https://github.com/MMFoundation/WallpaperMachine)이 개발합니다. 앱에는 [GNU GPL v3 only](LICENSE)가 적용되며, 서드 파티 구성 요소는 각자의 라이선스를 따릅니다. [LICENSING.md](LICENSING.md)와 [원본 프로젝트의 감사 인사](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md)를 참고하세요.

<details>
<summary>원본 프로젝트 후원자</summary>

<!-- supporters:start: written by scripts/update_sponsors.py from the website's thank-you wall; edits here are overwritten -->
<p align="center">
  <a href="https://www.wallpapermachine.app/#sponsors"><img src="https://www.wallpapermachine.app/sponsors/wall?v=830aa3344e7e" width="100%" alt="WallpaperMachine Priority Support members: xwei12, umitsurumi, ReinforceZwei, hahagei2580, 你识认我, Yanami, LettuceWeng, Slikk878, 我懶得想, ZhuLegend, Muchacho Lindo, pardo, backtosq1. 13 Priority Support members on the wall. 7 more stay private."></a>
</p>
<!-- supporters:end -->

</details>
