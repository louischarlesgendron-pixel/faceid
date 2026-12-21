# Architecture

```
 sudo ──► /etc/pam.d/sudo ──► include sudo_local
                                  │
                                  ▼
             auth sufficient pam_faceunlock.so ──fork/exec (timeout)──► /usr/local/libexec/faceunlock verify --user U
                │  match → PAM_SUCCESS (done)                               │
                │  anything else → PAM_IGNORE                               ├─ AVFoundation: camera frames
                ▼                                                           ├─ Vision: one face, landmarks, eye openness
             pam_tid.so (Touch ID, if enabled) ─► password                  ├─ Core ML: face embedding
                                                                            └─ cosine match vs /var/db/macfaceunlock/U.json
```

## Verification

1. Open the camera (640x480).
2. For each frame: require exactly one face, crop it, embed it, and score it against every
   enrolled embedding for this user (best cosine similarity).
3. Track eye openness for the blink check.
4. Succeed when N consecutive frames (default 3) score at or above the threshold (default 0.80)
   **and** a blink has been seen. Otherwise give up at the timeout.

Exit code 0 means match. The PAM module treats every other result as "ignore".

## Enrollment

`sudo faceunlock enroll` captures 15 frames spaced 250 ms apart while you turn your head a
little, and stores their embeddings as one template. Several templates per user are allowed.
Templates record which model made them; switching models means re-enrolling.

## Lock screen

Researched December 2026. Three routes, none shipped yet:

1. **Authorization plugin** in `system.login.screensaver`. This is the only official hook.
   Apple DTS has called these plugins effectively deprecated and recommends against new ones.
   Developers report that on macOS 26 and 27, editing the screensaver rule makes Touch ID
   unlock leave the plugin UI up and re-lock the screen (FB22289735), and that plugin views
   can fail to load at the lock screen. This conflicts with the project's core rule.
   - https://developer.apple.com/forums/thread/851093
   - https://developer.apple.com/forums/thread/819454
   - https://developer.apple.com/forums/thread/857011
2. **Password autofill**: a user-level agent watches for the lock screen, verifies the face,
   and types the password stored in the Keychain. It never touches the authorization
   database, so Touch ID keeps working. The commercial Mac ID app appears to work this way.
   Costs: the login password is stored (Keychain-protected), and whether synthetic keyboard
   input reaches the lock screen needs testing on current macOS.
3. **Wait for Apple**: file an enhancement request for a supported third-party biometric
   hook, as DTS suggests.

Route 2 is implemented as an opt-in experiment (December 2026). See SECURITY.md.
