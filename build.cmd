@echo off
setlocal
pushd "%~dp0desktop" || exit /b 1
where node >nul 2>&1
if not errorlevel 1 (node tool\check_snapshot.js || goto fail) else (echo Node unavailable: skipping player snapshot tests)
where flutter >nul 2>&1 || (echo Please install Flutter 3.32.8 and Visual Studio 2022 with Desktop development with C++. & goto fail)
call flutter config --enable-windows-desktop || goto fail
call flutter pub get || goto fail
call flutter build windows --release --no-pub || goto fail
set "out=build\windows\x64\runner\Release"
for %%F in (veil.exe flutter_windows.dll libmpv-2.dll WebView2Loader.dll data\icudtl.dat data\app.so data\flutter_assets\FontManifest.json) do if not exist "%out%\%%F" (echo Missing %%F & goto fail)
set "LIBMPV_LIBRARY_PATH=%CD%\%out%\libmpv-2.dll"
set "PATH=%CD%\%out%;%PATH%"
where ffmpeg >nul 2>&1 && set "VEIL_REQUIRE_HLS=1"
call flutter test --no-pub || goto fail
powershell -NoProfile -Command "$ErrorActionPreference='Stop'; Compress-Archive -Path '%out%\*' -DestinationPath '..\Veil-3.1.8-windows-x64.zip' -Force" || goto fail
popd
echo Built Veil-3.1.8-windows-x64.zip
if not defined CI pause
exit /b 0
:fail
popd
echo Build failed. Please check the messages above.
if not defined CI pause
exit /b 1
