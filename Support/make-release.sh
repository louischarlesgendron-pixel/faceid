#!/bin/bash
# Builds the prebuilt release that install.sh downloads:
#   build/release/FaceUnlock-macos-arm64.tar.gz and its .sha256
# Needs Xcode, and Python with coremltools for the face model (see Support/get-model.sh).
# The app is signed ad hoc so it doesn't carry anyone's developer identity; set
# FACEUNLOCK_SIGN_IDENTITY to sign with your own certificate instead.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(xcode-select -p)" == */CommandLineTools ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
OUT=build/release
STAGE="$OUT/FaceUnlock"
rm -rf "$OUT" && mkdir -p "$STAGE"

swift build -c release --product faceunlock
make -C pam
FACEUNLOCK_SIGN_IDENTITY="${FACEUNLOCK_SIGN_IDENTITY:--}" ./Support/make-app.sh
[[ -d build/FaceEmbedding.mlpackage ]] || ./Support/get-model.sh

cp -R "build/Face Unlock.app" "$STAGE/"
cp .build/release/faceunlock pam/pam_faceunlock.so "$STAGE/"
strip -S "$STAGE/faceunlock"
codesign --force --options runtime --entitlements Support/app.entitlements --timestamp=none --sign - "$STAGE/faceunlock"
cp -R build/FaceEmbedding.mlpackage "$STAGE/"
cp LICENSE "$STAGE/LICENSE"
cat > "$STAGE/NOTICE-SFace.txt" <<'NOTICE'
FaceEmbedding.mlpackage is OpenCV Zoo's SFace face recognition model
(face_recognition_sface_2021dec), converted to Core ML by tools/convert_sface.py.
Licensed under the Apache License 2.0: https://www.apache.org/licenses/LICENSE-2.0
Source: https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface
NOTICE

if grep -rqaF "$HOME/" "$STAGE"; then
    echo "The release contains the path of your home folder:" >&2
    grep -rlaF "$HOME/" "$STAGE" >&2
    exit 1
fi

ASSET=FaceUnlock-macos-arm64.tar.gz
COPYFILE_DISABLE=1 tar -czf "$OUT/$ASSET" -C "$OUT" FaceUnlock
(cd "$OUT" && shasum -a 256 "$ASSET" > "$ASSET.sha256")
# install.sh only accepts this exact file.
SHA=$(awk '{print $1}' "$OUT/$ASSET.sha256")
VERSION=$(plutil -extract CFBundleShortVersionString raw Support/app-Info.plist)
sed -i '' -e "s/^SHA256=.*/SHA256=\"$SHA\"/" -e "s/^VERSION=.*/VERSION=\"$VERSION\"/" install.sh
echo "Built $OUT/$ASSET"
echo "install.sh now points at v$VERSION. Publish the release first, then push install.sh."
cat "$OUT/$ASSET.sha256"
