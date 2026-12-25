# Veil 3.1.5

Android、Windows、macOS 和 Linux 共用根目录的 `lib/`，包括列表、搜索、筛选、收藏、历史、播放控制、配置恢复和播放器来源校验。安卓入口为 `lib/main.dart`，桌面入口为 `desktop/lib/main.dart`。两个 pubspec 版本应同步更新，依赖锁分别维护。

## 原生播放器

四端均支持外接键盘。← / → 后退或前进 10 秒，按住 Shift 时改为 30 秒。长按方向键可连续跳转，空格播放或暂停，F 切换全屏。双击画面左右各 30% 的区域分别后退或前进 10 秒，双击中间播放或暂停。站点自带播放器的快捷键由站点决定。

## 构建

建议使用 Flutter 3.32.8，在对应操作系统上从仓库根目录运行下列命令。各脚本会获取依赖、运行对应测试并编译 Release 版本。安装 Node.js 18+ 后还会执行主播放器脚本回归测试。

| 系统 | 命令 | 产物 |
| --- | --- | --- |
| Android ARM64 | `bash build-android.sh` | `build/app/outputs/flutter-apk/app-release.apk` |
| Windows x64 | `.\build.cmd` | `Veil-3.1.5-windows-x64.zip` |
| macOS | `bash build.command` | `Veil-3.1.5-macOS-*.dmg` 和 SHA-256 文件 |
| Debian / Ubuntu | `bash build-linux.sh` | `build/Veil-3.1.5-*.deb` |

- Android 7.0+ 需要 JDK 17、Android SDK 35。根目录的 Flutter 工程使用 `vendor/video_player_android` 内保留原许可证的 Media3 插件，支持清晰度选择、时长更新和缓冲状态恢复。测试包使用本机调试证书，覆盖安装需相同签名，私钥不入库。
- Windows 需要 Visual Studio 2022 的「使用 C++ 的桌面开发」及 Windows SDK。启用开发人员模式以创建插件符号链接。解压时保留所有 DLL 和 data 文件夹，运行 veil.exe。请安装 Microsoft Edge WebView2 Runtime 111 或更高版本和 Visual C++ x64 运行库。
- macOS 目标版本为 12 或更高。安装完整 Xcode 和 CocoaPods。脚本验证二进制架构和镜像，采用本地签名，未做 Developer ID 分发签名或公证。
- Linux 需要 clang、cmake、ninja-build、pkg-config、libgtk-3-dev、libmpv-dev、libepoxy-dev、libwebkit2gtk-4.1-dev（WebKitGTK 2.40 或更新版本）及 dpkg-deb。

## 会话回归检查

两站分别测试。打开「更多 → 登录或手动验证」，在应用内站点窗口操作，等站点内容出现后关窗。检查原页自动刷新、搜索、筛选、翻页和详情。重启应用，检查有效的持久会话能否继续使用。验证过期时需再次手动操作。

Android 使用系统 WebView，Windows 使用 WebView2，macOS 使用 WKWebView，Linux 使用 WebKitGTK。浏览器管理站点数据。登录与人机验证相互独立。外部浏览器的登录不会同步，清除应用列表缓存也不会退出站点账号。

## 3.1.5 回归要点

- 检查首次起播、时长延迟返回时的续播和弱网卡顿恢复。暂停时连续按方向键或 Shift 加方向键，确认跳转后仍暂停，且进度不会越过片头或片尾。

- 在两站间切换，打开搜索面板，确认原页标题不变。关闭面板后再检查站点切换和返回。
- MissAV 空源详情会尝试用本机 WebView 读取。只接受主播放器关联的播放列表。若网页只在手动播放后提供地址，请在站点播放器中开始播放，安卓点「切换原生播放」，桌面关窗返回。原生播放器不导出浏览器 Cookie，受会话限制的媒体可留在站点播放器播放。
- 在偏好设置中单独清除站点会话后，检查重启后的登录状态和本地收藏。桌面受损配置会在原目录备份为 settings.json.invalid-时间戳。
- Linux 可用独立的 XDG_DATA_HOME 和 VEIL_SAMPLE 指向本地测试视频，在 desktop 下运行 flutter run -d linux -t tool/smoke.dart，检查悬停预览和播放进度。
