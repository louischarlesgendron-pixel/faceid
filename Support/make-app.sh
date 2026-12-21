#!/bin/bash
# Builds "Face Unlock.app" into ./build from the SwiftPM product. No Xcode project needed.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
swift build -c release --product FaceUnlock
APP="build/Face Unlock.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/FaceUnlock" "$APP/Contents/MacOS/FaceUnlock"
cp Support/app-Info.plist "$APP/Contents/Info.plist"
# Ad-hoc signature so macOS remembers the camera permission between launches.
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"
