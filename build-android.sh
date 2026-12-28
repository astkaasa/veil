#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
flutter pub get
javac -d build/site-tests tool/{Sites,PipExit}Test.java android/app/src/main/java/app/lume/veil/{Sites,PipExit}.java
java -ea -cp build/site-tests app.lume.veil.SitesTest
java -ea -cp build/site-tests app.lume.veil.PipExitTest
if command -v node >/dev/null; then node desktop/tool/check_snapshot.js; else echo "Node unavailable: skipping player snapshot tests"; fi
flutter test --no-pub
flutter build apk --release --target-platform android-arm64 --no-pub
