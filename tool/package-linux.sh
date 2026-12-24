#!/usr/bin/env bash
# Package an already built Flutter Linux release for Debian or Ubuntu.
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
version=$(sed -n 's/^version: \([^+]*\).*/\1/p' desktop/pubspec.yaml)
case "$(uname -m)" in
  x86_64) flutter_arch=x64; arch=amd64 ;;
  aarch64) flutter_arch=arm64; arch=arm64 ;;
  *) echo "Unsupported architecture" >&2; exit 1 ;;
esac
bundle="desktop/build/linux/$flutter_arch/release/bundle"
test -x "$bundle/veil" || { echo "Build desktop for Linux first" >&2; exit 1; }
output="${1:-$PWD/build}"
mkdir -p "$output"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage"/{DEBIAN,opt/veil,usr/bin,usr/share/applications,usr/share/icons/hicolor/scalable/apps}
cp -R "$bundle/." "$stage/opt/veil/"
chmod -R a+rX "$stage/opt/veil"
ln -s /opt/veil/veil "$stage/usr/bin/veil"
install -m 644 desktop/linux/veil.svg "$stage/usr/share/icons/hicolor/scalable/apps/app.lume.veil.svg"
cat >"$stage/usr/share/applications/app.lume.veil.desktop" <<END
[Desktop Entry]
Name=Veil
Type=Application
Exec=/opt/veil/veil %u
StartupWMClass=app.lume.veil
Icon=app.lume.veil
Categories=AudioVideo;Video;
Terminal=false
END
cat >"$stage/DEBIAN/control" <<END
Package: veil
Version: $version
Architecture: $arch
Maintainer: Veil <veil@localhost>
Section: video
Priority: optional
Depends: libc6 (>= 2.34), libstdc++6 (>= 11), libgtk-3-0t64 | libgtk-3-0, libmpv2, libwebkit2gtk-4.1-0 (>= 2.40), libepoxy0, ca-certificates
Recommends: fonts-noto-cjk
Description: Veil desktop media reader
 Native Flutter interface and video playback for Linux.
END
chmod 755 "$stage" "$stage/DEBIAN"
chmod 644 "$stage/DEBIAN/control" "$stage/usr/share/applications/app.lume.veil.desktop"
dpkg-deb --root-owner-group -Zxz -z5 --build "$stage" "$output/Veil-$version-$arch.deb"
