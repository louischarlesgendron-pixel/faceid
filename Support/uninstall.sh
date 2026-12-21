#!/bin/bash
# Removes face auth from sudo and deletes the helper, module and all face data.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo."; exit 1; }
if [[ -f /etc/pam.d/sudo_local ]]; then
  grep -v pam_faceunlock.so /etc/pam.d/sudo_local > /etc/pam.d/sudo_local.new || true
  mv /etc/pam.d/sudo_local.new /etc/pam.d/sudo_local
  chmod 444 /etc/pam.d/sudo_local
fi
rm -f /usr/local/libexec/faceunlock /usr/local/lib/pam/pam_faceunlock.so
rm -rf /var/db/macfaceunlock "/Applications/Face Unlock.app"
echo "Face unlock removed. sudo is back to Touch ID / password only."
