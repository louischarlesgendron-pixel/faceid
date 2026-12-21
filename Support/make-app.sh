#!/bin/bash
# Builds "Face Unlock.app" into ./build from the SwiftPM product. No Xcode project needed.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
# SwiftUI's @State is a macro whose plugin ships with Xcode, not the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == *CommandLineTools* && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build -c release --product FaceUnlockApp
APP="build/Face Unlock.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/FaceUnlockApp" "$APP/Contents/MacOS/FaceUnlock"
cp Support/app-Info.plist "$APP/Contents/Info.plist"
# Ad-hoc signature so macOS remembers the camera permission between launches.
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"
