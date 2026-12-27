#!/bin/bash
# Installs the helper, the PAM module and Face Unlock.app. Does not switch anything on.
# Run from the repo root:  sudo ./Support/install.sh
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_USER="${SUDO_USER:-}"
CLI="$REPO/.build/release/faceunlock"
PAM="$REPO/pam/pam_faceunlock.so"
APP="$REPO/build/Face Unlock.app"

# Build as the real user so no root-owned files end up in the repo. When there is no
# SUDO_USER (for example from the macOS administrator prompt), only copy what is already built:
#   swift build -c release --product faceunlock && make -C pam && ./Support/make-app.sh
if [[ -n "$BUILD_USER" && "$BUILD_USER" != root ]]; then
    echo "Building (as $BUILD_USER)…"
    # Only the CLI here; make-app.sh builds the app (which needs Xcode for SwiftUI macros).
    sudo -u "$BUILD_USER" swift build -c release --package-path "$REPO" --product faceunlock
    sudo -u "$BUILD_USER" make -C "$REPO/pam"
    sudo -u "$BUILD_USER" "$REPO/Support/make-app.sh"
else
    echo "Not run through sudo: installing what is already built."
fi
for f in "$CLI" "$PAM" "$APP"; do
    [[ -e "$f" ]] || { echo "Missing $f. Build it first as your user (see the comment above)."; exit 1; }
done

install -d -o root -g wheel -m 755 /usr/local/libexec /usr/local/lib/pam
install -o root -g wheel -m 755 "$CLI" /usr/local/libexec/faceunlock
install -o root -g wheel -m 444 "$PAM" /usr/local/lib/pam/pam_faceunlock.so
install -d -o root -g wheel -m 755 /var/db/macfaceunlock

# Copy the app in full before touching the installed one.
NEW="/Applications/.Face Unlock.app.new"
rm -rf "$NEW"
cp -R "$APP" "$NEW"
rm -rf "/Applications/Face Unlock.app"
mv "$NEW" "/Applications/Face Unlock.app"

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
