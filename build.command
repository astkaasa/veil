#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if command -v node >/dev/null; then node desktop/tool/check_snapshot.js; else echo "Node unavailable: skipping player snapshot tests"; fi
root="$PWD"
[[ $(uname -s) == Darwin ]] || { echo "This build requires macOS and Xcode."; exit 1; }
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
# Distribution is opt-in. Credentials stay in the macOS build keychain.
identity="${VEIL_DEVELOPER_ID:-}"
profile="${VEIL_NOTARY_PROFILE:-}"
if [[ -n "$identity" || -n "$profile" ]]; then
  [[ -n "$identity" && -n "$profile" ]] || { echo 'Set both VEIL_DEVELOPER_ID and VEIL_NOTARY_PROFILE for distribution.' >&2; exit 1; }
  xcrun --find notarytool >/dev/null
fi
xcodebuild -version
command -v pod >/dev/null || { echo "Install CocoaPods first (brew install cocoapods)."; exit 1; }
if ! command -v flutter >/dev/null; then
  sdk="$HOME/Library/Caches/VeilBuild/flutter-3.32.8"
  if [[ ! -x "$sdk/bin/flutter" ]]; then
    echo "Download Flutter 3.32.8 into $sdk?"
    read -r -p 'Proceed [y/N] ' answer
    [[ $answer == y || $answer == Y ]] || exit 1
    mkdir -p "$(dirname "$sdk")"
    git clone --depth 1 --branch 3.32.8 https://github.com/flutter/flutter.git "$sdk"
    [[ $(git -C "$sdk" rev-parse HEAD) == edada7c56edf4a183c1735310e123c7f923584f1 ]]
  fi
  export PATH="$sdk/bin:$PATH"
fi
cd desktop
flutter --version
flutter pub get
flutter build macos --release --no-pub
app="$PWD/build/macos/Build/Products/Release/veil.app"
test -x "$app/Contents/MacOS/veil"
test -d "$app/Contents/Frameworks/App.framework"
test -d "$app/Contents/Frameworks/FlutterMacOS.framework"
mpv=$(find "$app/Contents/Frameworks" -type f \( -iname Mpv -o -iname 'libmpv*.dylib' \) -print | sed -n '1p')
if [[ -n "$mpv" ]]; then
  export LIBMPV_LIBRARY_PATH="$mpv"
  export DYLD_FRAMEWORK_PATH="$app/Contents/Frameworks${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}"
fi
if command -v ffmpeg >/dev/null; then export VEIL_REQUIRE_HLS=1; fi
flutter test --no-pub
if [[ -n "$identity" ]]; then
  # Sign nested code inside out before sealing the app with its sandbox entitlements.
  while IFS= read -r -d '' item; do
    codesign --force --options runtime --timestamp --sign "$identity" "$item"
  done < <(find "$app/Contents/Frameworks" -depth \
    \( -type f -name '*.dylib' -o -type d -name '*.framework' \) -print0)
  codesign --force --options runtime --timestamp --sign "$identity" \
    --entitlements macos/Runner/Release.entitlements "$app"
fi
codesign --verify --deep --strict --verbose=2 "$app"
archs="$(lipo -archs "$app/Contents/MacOS/veil")"
for a in $archs; do
  lipo -verify_arch "$a" "$app/Contents/Frameworks/App.framework/App"
  lipo -verify_arch "$a" "$app/Contents/Frameworks/FlutterMacOS.framework/FlutterMacOS"
done
echo "Architectures: $archs"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/image"
ditto "$app" "$tmp/image/Veil.app"
ln -s /Applications "$tmp/image/Applications"
file="Veil-3.1.8-macOS-${archs// /-}.dmg"
hdiutil create -volname Veil -srcfolder "$tmp/image" -format UDZO "$tmp/$file"
if [[ -n "$profile" ]]; then
  codesign --force --timestamp --sign "$identity" "$tmp/$file"
  xcrun notarytool submit "$tmp/$file" --keychain-profile "$profile" --wait
  xcrun stapler staple "$tmp/$file"
  xcrun stapler validate "$tmp/$file"
  spctl --assess --type open --context context:primary-signature "$tmp/$file"
else
  echo 'Local build only. This disk image is not notarized.'
fi
hdiutil verify "$tmp/$file"
mv "$tmp/$file" "$root/$file"
cd "$root"
shasum -a 256 "$file" | tee "$file.sha256"
if [[ -z "${CI:-}" ]]; then open -R "$file"; fi
