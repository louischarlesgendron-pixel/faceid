#!/bin/bash
# Face Unlock: one-command uninstall.
#
#   curl -fsSL https://raw.githubusercontent.com/louischarlesgendron-pixel/faceid/main/uninstall.sh | bash
#
# Takes face unlock out of sudo, removes the lock screen helper and its saved password, and
# deletes the app, the helper, the PAM module and all face data. Asks for your password once.
set -euo pipefail

main() {
    set -euo pipefail
    # sudo: remove only our line from Apple's local override file.
    if [[ -f /etc/pam.d/sudo_local ]] && grep -q pam_faceunlock.so /etc/pam.d/sudo_local; then
        grep -v pam_faceunlock.so /etc/pam.d/sudo_local > /etc/pam.d/sudo_local.new || true
        mv /etc/pam.d/sudo_local.new /etc/pam.d/sudo_local
        chown root:wheel /etc/pam.d/sudo_local
        chmod 444 /etc/pam.d/sudo_local
    fi
    # Lock screen helper and its Keychain item, for the user who ran this.
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]]; then
        uid=$(id -u "$SUDO_USER")
        home=$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory | awk '{print $2}')
        launchctl bootout "gui/$uid/dev.faceid.FaceUnlock.lockagent" 2>/dev/null || true
        rm -f "$home/Library/LaunchAgents/dev.faceid.FaceUnlock.lockagent.plist"
        sudo -u "$SUDO_USER" security delete-generic-password -s dev.faceid.FaceUnlock.lockscreen >/dev/null 2>&1 || true
        sudo -u "$SUDO_USER" defaults delete dev.faceid.FaceUnlock >/dev/null 2>&1 || true
    fi
    pkill -f "/Applications/Face Unlock.app/Contents/MacOS/FaceUnlock" 2>/dev/null || true
    rm -f /usr/local/libexec/faceunlock /usr/local/lib/pam/pam_faceunlock.so
    rm -rf /var/db/macfaceunlock "/Applications/Face Unlock.app"
    echo "Face Unlock removed. sudo and the lock screen are back to Touch ID and your password."
}

if [[ $EUID -ne 0 ]]; then
    echo "Removing Face Unlock (macOS will ask for your password)…"
    exec sudo /bin/bash -c "$(declare -f main); main"
fi
main
