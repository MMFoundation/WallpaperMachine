# WallpaperMachine cho x86_64

Tiếng Việt · [English](README.md)

WallpaperMachine phát hình nền động dạng cảnh, video và web của Wallpaper Engine trên macOS. Bản cộng đồng này dựa trên [WallpaperMachine 1.17.0 của MMFoundation](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0).

**[Tải WallpaperMachine 0.1.0 cho x86_64](https://github.com/xnpty/WallpaperMachine/releases/download/v0.1.0/WallpaperMachine-0.1.0-x86_64.dmg)** · [Ghi chú phát hành và mã SHA-256](https://github.com/xnpty/WallpaperMachine/releases/tag/v0.1.0)

## Tương thích

| Phần cứng | Bản phù hợp |
| --- | --- |
| Intel x86_64 | Bản này yêu cầu **macOS 26 Tahoe**. Đã kiểm tra khởi động ứng dụng và cài SteamCMD trên Intel. |
| AMD x86_64 Hackintosh | Bản này yêu cầu **macOS 26 Tahoe** và tăng tốc đồ họa Metal hoạt động. Chưa xác minh khả năng chạy trên AMD. |
| Apple silicon (M1 trở lên) | Dùng [bản Apple silicon chính chủ](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.17.0), hỗ trợ macOS 15 Sequoia trở lên. |

## Cài đặt

1. Mở DMG rồi kéo **WallpaperMachine** vào thư mục **Applications**.
2. Mở WallpaperMachine từ Applications. Bản này được ký cục bộ và chưa được Apple notarize. Nếu macOS chặn lần mở đầu tiên, xem [hướng dẫn của Apple](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac).
3. Để tải hình nền từ Steam Workshop, làm theo hướng dẫn trong ứng dụng và đăng nhập bằng tài khoản Steam sở hữu Wallpaper Engine. Bản này đã sửa lỗi `Bad CPU type in executable` khi cài SteamCMD trên x86_64.

Các bản x86_64 mới sẽ được đăng trong [mục Releases của fork](https://github.com/xnpty/WallpaperMachine/releases). Bản này đã tắt cập nhật trong ứng dụng.

## Tính năng

- Duyệt Steam Workshop mà không cần đăng nhập, hoặc nhập video và ảnh của bạn.
- Phát hình nền dạng cảnh, video và web. Khả năng tương thích tùy từng hình nền. Hình nền dạng cảnh cần tài nguyên dùng chung từ bản Wallpaper Engine bạn sở hữu.
- Xem thêm về màn hình, danh sách phát và các tính năng khác trong [README của dự án gốc](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md#the-app).

![Thư viện hình nền và khung tùy chọn trong giao diện tối của WallpaperMachine, từ dự án gốc](https://github.com/user-attachments/assets/9526d41a-4764-4df9-a678-22d75982a7fd)

## Mã nguồn và ghi công

Xem [hướng dẫn build cho x86_64](https://github.com/xnpty/WallpaperMachine/blob/v0.1.0/docs/intel-build.md) nếu muốn tự build. Thư mục **Source** trong DMG chứa mã nguồn tương ứng, các thư viện phụ thuộc, hướng dẫn build và giấy phép.

WallpaperMachine do [MMFoundation và các cộng tác viên](https://github.com/MMFoundation/WallpaperMachine) phát triển. Ứng dụng dùng [giấy phép GNU GPL v3 only](LICENSE). Các thành phần bên thứ ba giữ giấy phép riêng. Xem [thông tin giấy phép](LICENSING.md) và [ghi công của dự án gốc](https://github.com/MMFoundation/WallpaperMachine/blob/v1.17.0/README.md).

[Tài liệu dự án](docs/README.md)
