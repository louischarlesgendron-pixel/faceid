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
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# macOS ties camera and Accessibility permissions to the signature. An ad-hoc signature
# changes with every build, so each rebuild silently loses them (and the lock-screen
# helper can't ask again while the screen is locked). Use a stable identity when there
# is one: FACEUNLOCK_SIGN_IDENTITY, else the first "Apple Development" certificate.
IDENTITY="${FACEUNLOCK_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY=$(security find-identity -p codesigning -v 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
fi
# The hardened runtime stops other programs from loading code into the app, which can read the
# saved password and use the camera and Accessibility. It needs the camera entitlement.
SIGN=(codesign --force --options runtime --entitlements Support/app.entitlements --timestamp=none)
# Debug symbols contain the path of your home folder.
strip -S "$APP/Contents/MacOS/FaceUnlock"
if [[ -n "$IDENTITY" && "$IDENTITY" != - ]]; then
    "${SIGN[@]}" --sign "$IDENTITY" "$APP"
    echo "Signed with $IDENTITY"
else
    "${SIGN[@]}" --sign - "$APP"
    echo "Signed ad hoc: camera and Accessibility permissions reset after each rebuild."
fi
codesign -d --verbose=2 "$APP" 2>&1 | grep 'flags=.*runtime' >/dev/null || { echo "The app isn't protected by the hardened runtime." >&2; exit 1; }
echo "Built $APP"
