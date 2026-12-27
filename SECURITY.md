# Security model

## What this protects against

- Someone at your Mac who is **not** you and has no photo or video of you.
- Casual use of a printed photo (the blink check fails on a still image).

## What this does NOT protect against

- **Video replay.** A video of you blinking, shown on a phone, can pass the blink check.
  A 2D webcam cannot measure depth, so this cannot be fully fixed in software.
- **Close relatives and look-alikes.** Accuracy depends on the installed model and threshold.
- **An attacker who is already root.** They don't need your face.
- **Lighting tricks and adversarial images** against the embedding model.

## Design decisions

| Decision | Why |
|---|---|
| PAM module only returns `PAM_SUCCESS` or `PAM_IGNORE` | Face can never lock you out or block Touch ID / password |
| Helper must be root-owned and not group/world writable | A user-level process can't swap in a helper that always says "match" |
| Face templates in `/var/db/macfaceunlock`, root-owned, mode 0600 | Malware running as you can't enroll an attacker's face |
| PAM module execs the helper directly with a clean environment | No socket or XPC service a user process could impersonate |
| Remote sessions are skipped, using the login session macOS records | Prevents an SSH attacker from using your face at the desk to get root |
| A face match for `sudo` needs a click on Approve | Any program can run `sudo` while you sit at your Mac. The dialog shows the command and who asked |
| Exactly one face must be visible | Avoids matching you while someone else is at the keyboard |
| Several consecutive matching frames + a blink from the same, uninterrupted face | Single-frame flukes and still photos are rejected, also when someone else blinks first |
| Hard timeout (default 4 s for the camera, plus 15 s to approve) | A hung camera never stalls the prompt for long |
| Hardened runtime on the app and helper | Other programs can't load code into the app to use its camera, Accessibility or saved password |
| Dev embedder can't be used by the PAM path | The insecure fallback can't silently become your auth |

## Lock screen unlock (experimental, opt-in)

Turned on from the app. It does **not** use an authorization plugin and does not change the
macOS authorization database, so Touch ID, Apple Watch and the password field are untouched.

How it works: a LaunchAgent runs the app binary with `--lock-agent` in your session. When the
display wakes, the screen locks (if "Start scanning" is set to "When the screen locks or wakes"),
or the mouse moves after 5 seconds, it runs the
same face check as sudo. It follows the "Require a blink" setting, which is on by default; with
it off, a photo of your face could unlock the Mac, so it asks for 3 matching frames instead of 2. On a match it reads your login password
from the login Keychain and types it into the lock screen with Accessibility, then presses Return.

What this costs:
- **Your login password is stored** in the login Keychain, readable by this app without a prompt.
  Anyone who passes the face check, including with a video of you, gets in.
- The helper runs as you, so your face templates get a read ACL for your account only
  (`chmod +a "<you> allow read"`). Writing them still needs root.
- Malware already running as you and holding Accessibility could also type, but it could do far
  worse anyway.

Safeguards: never starts typing if you've pressed a key in the last 2 s; checks before every key
that the screen is still locked and your account is on screen; after 5 scans in a row that see a
face but don't match, it waits until you unlock another way; if the saved password turns out to be
wrong it pauses itself until you set it up again, so a changed password can't trigger account lockout; turning the switch off removes the LaunchAgent and
deletes the stored password.

## Things still to harden

- Templates are stored as plain embeddings. They are root-only, but encrypting them with a
  key in the System keychain would help against disk theft without FileVault.
- Add a configurable "face + password" mode for people who want face as a second factor
  rather than an alternative.
- With lock screen unlock on, programs running as you can read your face templates. Matching in
  a root helper would fix that.
- Releases aren't notarized by Apple. `install.sh` holds the checksum of the exact file it accepts.

## Reporting a vulnerability

Please open a private security advisory on the GitHub repository rather than a public issue.
