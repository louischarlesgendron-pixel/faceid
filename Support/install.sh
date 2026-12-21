#!/bin/bash
# Installs the helper, the PAM module and Face Unlock.app. Does not switch anything on.
# Run from the repo root:  sudo ./Support/install.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_USER="${SUDO_USER:-$USER}"

echo "Building (as $BUILD_USER)…"
# Only the CLI here; make-app.sh builds the app (which needs Xcode for SwiftUI macros).
sudo -u "$BUILD_USER" swift build -c release --package-path "$REPO" --product faceunlock
sudo -u "$BUILD_USER" make -C "$REPO/pam"

install -d -o root -g wheel -m 755 /usr/local/libexec /usr/local/lib/pam
install -o root -g wheel -m 755 "$REPO/.build/release/faceunlock" /usr/local/libexec/faceunlock
install -o root -g wheel -m 444 "$REPO/pam/pam_faceunlock.so" /usr/local/lib/pam/pam_faceunlock.so
install -d -o root -g wheel -m 755 /var/db/macfaceunlock

echo "Building the app…"
sudo -u "$BUILD_USER" "$REPO/Support/make-app.sh"
rm -rf "/Applications/Face Unlock.app"
cp -R "$REPO/build/Face Unlock.app" /Applications/

# sudo is NOT switched on here. Turn it on in the app, or with:
#   sudo /usr/local/libexec/faceunlock enable-sudo
# That adds one `auth sufficient pam_faceunlock.so` line at the top of
# /etc/pam.d/sudo_local (backed up first). A match skips the rest; anything
# else falls through to Touch ID (if enabled) and then the password.

echo
echo "Installed. Open Face Unlock from /Applications to:"
echo "  1. Choose a face recognition model (see docs/MODELS.md)"
echo "  2. Set up your face"
echo "  3. Turn on Face Unlock for sudo"
echo "Keep one Terminal window with sudo open the first time you try it."
