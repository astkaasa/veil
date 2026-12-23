# Veil 3.1.0 · Windows x64 构建

基于 80cc0dc 的 Flutter 桌面端和共享代码。已移除仅 Android 使用的本地依赖覆盖。此目录只含源码和打包脚本。

## 在 Windows 上构建

1. 安装 Git、Flutter 3.32.8、Visual Studio 2022，勾选「使用 C++ 的桌面开发」及 Windows SDK。把 Flutter 的 bin 目录加入 PATH，启用 Windows 开发人员模式以便创建插件符号链接。
2. 完整解压到短路径，例如 C:\VeilBuild。联网双击 build.cmd。脚本启用 Flutter Windows 桌面支持、获取依赖、执行测试和 Release 编译，并检查核心文件。
3. 构建成功后，根目录会出现 Veil-3.1.0-windows-x64.zip。解压到单独目录，保留 data 和所有 DLL，运行 veil.exe。目标电脑可能需要 Microsoft Visual C++ 2015–2022 x64 运行库以及 Edge WebView2 Runtime。

## 使用 GitHub Actions 构建

在空的私有仓库中提交本目录下的 .github、build.cmd、pubspec.yaml、lib 和 desktop，确保 .github/workflows/windows.yml 位于仓库根目录对应路径。推送会触发 Windows 任务，使用账户的 Actions 额度。任务通过后，进入 Actions 下的 Windows x64 运行记录，在 Artifacts 下载 Veil-Windows-x64。解开外层压缩包即可得到发行 ZIP，产物保留 3 天。

脚本不会上传本机设置或浏览记录。发布包未做代码签名。
