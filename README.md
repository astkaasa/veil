# Veil 3.1.7

Android、Windows、macOS 和 Linux 共用根目录的 `lib/`，包括列表、搜索、筛选、收藏、历史、播放控制、配置恢复和播放器来源校验。安卓入口为 `lib/main.dart`，桌面入口为 `desktop/lib/main.dart`。两个 pubspec 版本应同步更新，依赖锁分别维护。

## 原生播放器

四端均支持外接键盘。← / → 后退或前进 10 秒，按住 Shift 时改为 30 秒。长按方向键可连续跳转，空格播放或暂停，F 切换全屏。双击画面左右各 30% 的区域分别后退或前进 10 秒，双击中间播放或暂停。站点自带播放器的快捷键由站点决定。

## 构建

建议使用 Flutter 3.32.8，在对应操作系统上从仓库根目录运行下列命令。各脚本会获取依赖、运行对应测试并编译 Release 版本。安装 Node.js 18+ 后还会执行主播放器脚本回归测试。

| 系统 | 命令 | 产物 |
| --- | --- | --- |
| Android ARM64 | `bash build-android.sh` | `build/app/outputs/flutter-apk/app-release.apk` |
| Windows x64 | `.\build.cmd` | `Veil-3.1.7-windows-x64.zip` |
| macOS | `bash build.command` | `Veil-3.1.7-macOS-*.dmg` 和 SHA-256 文件 |
| Debian / Ubuntu | `bash build-linux.sh` | `build/Veil-3.1.7-*.deb` |

- Android 7.0+ 需要 JDK 17、Android SDK 35。根目录的 Flutter 工程使用 `vendor/video_player_android` 内保留原许可证的 Media3 插件，支持清晰度选择、时长更新和缓冲状态恢复。测试包使用本机调试证书，覆盖安装需相同签名，私钥不入库。
- Windows 需要 Visual Studio 2022 的「使用 C++ 的桌面开发」及 Windows SDK。启用开发人员模式以创建插件符号链接。解压时保留所有 DLL 和 data 文件夹，运行 veil.exe。请安装 Microsoft Edge WebView2 Runtime 111 或更高版本和 Visual C++ x64 运行库。
- macOS 目标版本为 12 或更高。安装完整 Xcode 和 CocoaPods。脚本验证二进制架构和镜像，默认采用本地签名，不会提交给 Apple。需要公证时，在构建机钥匙串准备好 Developer ID Application 证书与 notarytool 配置，显式设置 `VEIL_DEVELOPER_ID` 和 `VEIL_NOTARY_PROFILE`。此时脚本会对应用和镜像签名，将 DMG 提交 Apple 公证并验证票据。
- Linux 需要 clang、cmake、ninja-build、pkg-config、libgtk-3-dev、libmpv-dev、libepoxy-dev、libwebkit2gtk-4.1-dev（WebKitGTK 2.40 或更新版本）及 dpkg-deb。

GitHub Actions 工作流仅保留手动触发。启用后手动运行会检查共享代码、Android 插件、Java 站点规则和 Linux 真实 HLS 播放，再执行 Windows 构建。Linux 检查设置 `VEIL_REQUIRE_HLS=1`，缺少解码库或无法生成样片都会报错。

## 会话回归检查

两站分别测试。打开「更多 → 登录或手动验证」，在应用内站点窗口操作，等站点内容出现后关窗。检查原页自动刷新、搜索、筛选、翻页和详情。重启应用，检查有效的持久会话能否继续使用。验证过期时需再次手动操作。

Android 使用系统 WebView，Windows 使用 WebView2，macOS 使用 WKWebView，Linux 使用 WebKitGTK。浏览器管理站点数据。登录与人机验证相互独立。外部浏览器的登录不会同步，清除应用列表缓存也不会退出站点账号。

## 3.1.7 回归要点

- 总时长未知时，已播放时间应继续走动，时间推进时不应显示卡顿转圈。历史和列表只显示已看时间，直到获得总时长后再显示百分比。无痕模式不记录。
- 在有章节的视频上检查「上一处 / 下一处」。总时长未知时保留带时间戳的章节，热度峰值等时长确定后再计算。可定位的点播流支持在总时长未知时直接按秒跳转。其余请求最多等待 8 秒，超时取消手动跳转并提供站点播放入口。原有续播点仍然保留，时长可用且播放尚未越过续播点时才恢复。
- 全屏中遇到访问被拒时，可以直接选择站点播放器或刷新播放源。测试网络和缓存预览的时长补全以及退出后监听释放。

- 总时长未返回时，进度条可暂存百分比，方向键可累计相对位移。有效手动跳转优先于历史续播。切画质保留跳转目标及原超时期限，切走页面或锁屏后等回到前台再定位。暂停再播放不应回到片头。检查 401/403 时能否从错误提示直接切到站点播放器。
- Android 出现再缓冲后，同一播放器后续跳转采用 Media3 默认缓冲门槛。在弱网下检查首帧和连续跳转。
- 三种桌面系统可在 libmpv 和 FFmpeg 可用时自动生成本地 HLS 样片。系统搜索不到动态库时可通过 `LIBMPV_LIBRARY_PATH` 指定文件。也可在 desktop 目录用 `VEIL_HLS_SAMPLE=/absolute/path/test.m3u8 flutter test test/hls_test.dart` 运行本地 HLS 测试。使用 15 秒以上、带视频轨的点播列表，分片需在本地可读。测试通过延后传递时长模拟元数据晚到，走 DesktopVideo 和真实 libmpv 解码，省略 Flutter 窗口纹理。

- 检查首次起播、时长延迟返回时的续播和弱网卡顿恢复。暂停时连续按方向键或 Shift 加方向键，确认跳转后仍暂停，且进度不会越过片头或片尾。

- 在两站间切换，打开搜索面板，确认原页标题不变。提交后搜索结果应留在主界面，保留导航栏。编辑搜索词不叠加页面，返回恢复原列表位置，前进恢复搜索和筛选。
- MissAV 空源详情会尝试用本机 WebView 读取。只接受主播放器关联的播放列表。若网页只在手动播放后提供地址，请在站点播放器中开始播放，安卓点「切换原生播放」，桌面关窗返回。原生播放器不导出浏览器 Cookie，受会话限制的媒体可留在站点播放器播放。桌面关窗后若仍为相同的被拒绝地址和浏览器标识，不再自动重复请求。
- 在偏好设置中单独清除站点会话后，检查重启后的登录状态和本地收藏。桌面受损配置会在原目录备份为 settings.json.invalid-时间戳。
- Linux 可用独立的 XDG_DATA_HOME 和 VEIL_SAMPLE 指向本地测试视频，在 desktop 下运行 flutter run -d linux -t tool/smoke.dart，检查悬停预览和播放进度。
