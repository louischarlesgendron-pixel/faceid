#!/bin/bash
# Face Unlock: one-command install.
#
#   curl -fsSL https://raw.githubusercontent.com/louischarlesgendron-pixel/faceid/main/install.sh | bash
#
# Downloads the prebuilt release (Apple silicon), checks it against the SHA-256 below, installs it and
# opens the app. Asks for your Mac password once. Nothing is switched on: sudo and the lock
# screen stay as they are until you turn them on in the app. Run it again to update.
set -euo pipefail
# Only the system's own tools, whatever is on your PATH.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

REPO="louischarlesgendron-pixel/faceid"
ASSET="FaceUnlock-macos-arm64.tar.gz"
# The release this script installs. Support/make-release.sh updates the checksum. Keeping it here,
# not next to the download, means a swapped download is refused.
VERSION="0.1.3"
SHA256="06d27efd9dcb6a439f2996ddc6989fb95abffeb36f50aa313a03bc9658228d7f"
URL="${FACEUNLOCK_RELEASE_URL:-https://github.com/$REPO/releases/download/v$VERSION}"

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
actual=$(shasum -a 256 "$TMP/$ASSET" | awk '{print $1}')
[[ "$actual" == "$SHA256" ]] || fail "Checksum mismatch. Nothing was installed."

if [[ -n "${FACEUNLOCK_DRY_RUN:-}" ]]; then
    bold "Dry run: download and checksum OK. Contents:"
    tar -tzf "$TMP/$ASSET" | cut -d/ -f1-2 | sort -u
    exit 0
fi

pkill -x -f "/Applications/Face Unlock.app/Contents/MacOS/FaceUnlock" 2>/dev/null || true

bold "Installing (macOS will ask for your password)…"
/usr/bin/sudo /bin/bash -s -- "$TMP/$ASSET" "$SHA256" <<'ROOT'
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
# Work on a copy only root can change, and check that copy: another program running as you
# could have swapped the download while the password prompt was open.
STAGE=$(mktemp -d /var/root/faceunlock.XXXXXX)
APP="/Applications/Face Unlock.app"
NEW="/Applications/.Face Unlock.app.new"
trap 'rm -rf "$STAGE" "$NEW"' EXIT
cp "$1" "$STAGE/release.tar.gz"
[[ "$(shasum -a 256 "$STAGE/release.tar.gz" | awk '{print $1}')" == "$2" ]] \
    || { echo "The download changed after it was checked. Nothing was installed." >&2; exit 1; }
tar -xzf "$STAGE/release.tar.gz" -C "$STAGE" --no-same-owner
P="$STAGE/FaceUnlock"
[[ -d "$P/Face Unlock.app" ]] || { echo "The download looks incomplete. Nothing was installed." >&2; exit 1; }
# Copy the app in full before touching the installed one.
rm -rf "$NEW"
cp -R "$P/Face Unlock.app" "$NEW"
xattr -dr com.apple.quarantine "$NEW" 2>/dev/null || true
install -d -o root -g wheel -m 755 /usr/local/libexec /usr/local/lib/pam /var/db/macfaceunlock
install -o root -g wheel -m 755 "$P/faceunlock" /usr/local/libexec/faceunlock
install -o root -g wheel -m 444 "$P/pam_faceunlock.so" /usr/local/lib/pam/pam_faceunlock.so
rm -rf "$APP"
mv "$NEW" "$APP"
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
