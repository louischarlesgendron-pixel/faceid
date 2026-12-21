#!/bin/bash
# Installs the helper and PAM module, then enables face auth for sudo only.
# Run from the repo root:  sudo ./Support/install.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_USER="${SUDO_USER:-$USER}"

echo "Building (as $BUILD_USER)…"
sudo -u "$BUILD_USER" swift build -c release --package-path "$REPO"
sudo -u "$BUILD_USER" make -C "$REPO/pam"

install -d -o root -g wheel -m 755 /usr/local/libexec /usr/local/lib/pam
install -o root -g wheel -m 755 "$REPO/.build/release/faceunlock" /usr/local/libexec/faceunlock
install -o root -g wheel -m 444 "$REPO/pam/pam_faceunlock.so" /usr/local/lib/pam/pam_faceunlock.so
install -d -o root -g wheel -m 700 /var/db/macfaceunlock

# sudo_local survives macOS updates (Sonoma and later). Face goes FIRST and is
# `sufficient`: a match skips the rest; anything else falls through to Touch ID
# (if you enabled pam_tid) and then the password.
LINE="auth       sufficient     /usr/local/lib/pam/pam_faceunlock.so timeout=4"
if [[ ! -f /etc/pam.d/sudo_local ]]; then
  cp /etc/pam.d/sudo_local.template /etc/pam.d/sudo_local
fi
if ! grep -q pam_faceunlock.so /etc/pam.d/sudo_local; then
  cp /etc/pam.d/sudo_local "/etc/pam.d/sudo_local.bak.$(date +%s)"
  { echo "$LINE"; cat /etc/pam.d/sudo_local; } > /etc/pam.d/sudo_local.new
  mv /etc/pam.d/sudo_local.new /etc/pam.d/sudo_local
  chmod 444 /etc/pam.d/sudo_local
fi

echo
echo "Installed. Next:"
echo "  1. Install a face model:  sudo /usr/local/libexec/faceunlock install-model <model.mlpackage>"
echo "  2. Enroll:                sudo /usr/local/libexec/faceunlock enroll"
echo "  3. KEEP THIS TERMINAL OPEN and test sudo in a new one before closing it."
