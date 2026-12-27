#!/bin/bash
# Face Unlock: one-command uninstall.
#
#   curl -fsSL https://raw.githubusercontent.com/louischarlesgendron-pixel/faceid/main/uninstall.sh | bash
#
# Takes face unlock out of sudo, removes the lock screen helper and its saved password, and
# deletes the app, the helper, the PAM module and all face data. Asks for your password once.
# If something can't be removed it carries on with the rest and tells you what is left.
set -euo pipefail

main() {
    # No "set -e" here: one failure must not leave the rest behind.
    set +e -u
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    local left=() user uid home item
    local service=dev.faceid.FaceUnlock.lockscreen

    # sudo: remove only our line from Apple's local override file.
    if [[ -f /etc/pam.d/sudo_local ]] && grep -q pam_faceunlock.so /etc/pam.d/sudo_local; then
        grep -v pam_faceunlock.so /etc/pam.d/sudo_local > /etc/pam.d/sudo_local.new
        # grep also fails when no other line is left (1); only 2 and up is a real error.
        if [[ $? -le 1 ]] && chown root:wheel /etc/pam.d/sudo_local.new && chmod 444 /etc/pam.d/sudo_local.new; then
            mv -f /etc/pam.d/sudo_local.new /etc/pam.d/sudo_local
        fi
        grep -q pam_faceunlock.so /etc/pam.d/sudo_local && left+=("the pam_faceunlock.so line in /etc/pam.d/sudo_local")
    fi

    # Lock screen helper and its Keychain item, for the user who ran this. In a root shell
    # there is no SUDO_USER, so use whoever is logged in at the screen.
    user="${SUDO_USER:-}"
    [[ -n "$user" && "$user" != root ]] || user=$(stat -f %Su /dev/console 2>/dev/null)
    uid=$(id -u "$user" 2>/dev/null)
    if [[ -n "$user" && "$user" != root && -n "$uid" ]]; then
        home=$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: *//p')
        [[ -n "$home" ]] || home="/Users/$user"
        launchctl bootout "gui/$uid/dev.faceid.FaceUnlock.lockagent" 2>/dev/null
        item="$home/Library/LaunchAgents/dev.faceid.FaceUnlock.lockagent.plist"
        rm -f "$item"
        [[ ! -e "$item" ]] || left+=("$item")
        as_user() { launchctl asuser "$uid" sudo -u "$user" -H "$@"; }
        as_user security delete-generic-password -s "$service" >/dev/null 2>&1
        # 44 means "no such item". Anything else and the password may still be there.
        as_user security find-generic-password -s "$service" >/dev/null 2>&1
        [[ $? -eq 44 ]] || left+=("your saved Mac password: open Keychain Access, search for \"Face Unlock\" and delete it")
        as_user defaults delete dev.faceid.FaceUnlock >/dev/null 2>&1
    else
        left+=("the lock screen helper and saved Mac password: run this again from your own account, without a root shell")
    fi

    pkill -f "/Applications/Face Unlock.app/Contents/MacOS/FaceUnlock" 2>/dev/null
    for item in /usr/local/libexec/faceunlock /usr/local/lib/pam/pam_faceunlock.so \
                /var/db/macfaceunlock "/Applications/Face Unlock.app"; do
        rm -rf "$item"
        [[ ! -e "$item" ]] || left+=("$item")
    done

    if (( ${#left[@]} )); then
        echo "Face Unlock is only partly removed. Still there:" >&2
        printf '  - %s\n' "${left[@]}" >&2
        return 1
    fi
    echo "Face Unlock removed. sudo and the lock screen are back to Touch ID and your password."
}

if [[ $EUID -ne 0 ]]; then
    echo "Removing Face Unlock (macOS will ask for your password)…"
    exec /usr/bin/sudo /bin/bash -c "$(declare -f main); main"
fi
main
