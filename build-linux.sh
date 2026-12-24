#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
(
  cd desktop
  flutter pub get
  flutter test --no-pub
  flutter build linux --release --no-pub
)
bash tool/package-linux.sh build
