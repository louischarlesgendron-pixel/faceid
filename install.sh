#!/bin/bash
# Face Unlock: one-command install.
#
#   curl -fsSL https://raw.githubusercontent.com/louischarlesgendron-pixel/faceid/main/install.sh | bash
#
# Downloads the latest prebuilt release (Apple silicon), checks its SHA-256, installs it and
# opens the app. Asks for your Mac password once. Nothing is switched on: sudo and the lock
# screen stay as they are until you turn them on in the app. Run it again to update.
set -euo pipefail

REPO="louischarlesgendron-pixel/faceid"
ASSET="FaceUnlock-macos-arm64.tar.gz"
URL="${FACEUNLOCK_RELEASE_URL:-https://github.com/$REPO/releases/latest/download}"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || fail "Face Unlock is for macOS."
[[ "$(uname -m)" == arm64 ]] || fail "Face Unlock needs a Mac with Apple silicon."
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 14 )) || fail "Face Unlock needs macOS 14 or later."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

bold "Downloading Face Unlock…"
curl -fL --progress-bar "$URL/$ASSET" -o "$TMP/$ASSET" || fail "Download failed."
curl -fsSL "$URL/$ASSET.sha256" -o "$TMP/$ASSET.sha256" || fail "Checksum download failed."
expected=$(awk '{print $1}' "$TMP/$ASSET.sha256")
actual=$(shasum -a 256 "$TMP/$ASSET" | awk '{print $1}')
[[ -n "$expected" && "$expected" == "$actual" ]] || fail "Checksum mismatch. Nothing was installed."
tar -xzf "$TMP/$ASSET" -C "$TMP"
PAYLOAD="$TMP/FaceUnlock"
[[ -d "$PAYLOAD/Face Unlock.app" ]] || fail "The download looks incomplete. Nothing was installed."

if [[ -n "${FACEUNLOCK_DRY_RUN:-}" ]]; then
    bold "Dry run: download and checksum OK. Contents:"
    ls "$PAYLOAD"
    exit 0
fi

pkill -x -f "/Applications/Face Unlock.app/Contents/MacOS/FaceUnlock" 2>/dev/null || true

bold "Installing (macOS will ask for your password)…"
sudo /bin/bash -s -- "$PAYLOAD" <<'ROOT'
set -euo pipefail
P="$1"
install -d -o root -g wheel -m 755 /usr/local/libexec /usr/local/lib/pam /var/db/macfaceunlock
install -o root -g wheel -m 755 "$P/faceunlock" /usr/local/libexec/faceunlock
install -o root -g wheel -m 444 "$P/pam_faceunlock.so" /usr/local/lib/pam/pam_faceunlock.so
rm -rf "/Applications/Face Unlock.app"
cp -R "$P/Face Unlock.app" /Applications/
xattr -dr com.apple.quarantine "/Applications/Face Unlock.app" 2>/dev/null || true
# The face model. Kept on update, so your Matching setting isn't reset.
if [[ ! -d /var/db/macfaceunlock/FaceEmbedding.mlmodelc ]]; then
    /usr/local/libexec/faceunlock install-model "$P/FaceEmbedding.mlpackage" >/dev/null
fi
ROOT

# If the lock screen helper is already set up, restart it on the new version.
launchctl kickstart -k "gui/$(id -u)/dev.faceid.FaceUnlock.lockagent" 2>/dev/null || true

bold "Face Unlock is installed."
echo "Opening the app: set up your face, then choose where to use it."
echo "To remove it:  curl -fsSL https://raw.githubusercontent.com/$REPO/main/uninstall.sh | bash"
open "/Applications/Face Unlock.app"
