#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if command -v node >/dev/null; then node desktop/tool/check_snapshot.js; else echo "Node unavailable: skipping player snapshot tests"; fi
(
  cd desktop
  flutter pub get
  flutter test --no-pub
  flutter build linux --release --no-pub
)
bash tool/package-linux.sh build
