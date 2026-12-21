# Mac Face Unlock

Open-source face authentication for macOS using the built-in or an external webcam.
Enroll your face once, then `sudo` (and other PAM prompts) can accept your face as an
alternative to Touch ID or your password.

> **Read this first.** A normal webcam is a 2D camera. Apple's Face ID uses a depth
> sensor and an attention check in the Secure Enclave; this project has neither.
> A good enough photo or video of you may fool it. The built-in blink check stops a
> printed photo, not a video replay. Treat face unlock as a **convenience**, roughly as
> strong as a short PIN that someone can photograph. Do not use it on a Mac that holds
> anything you would not protect with a 4-digit PIN. See [SECURITY.md](SECURITY.md).

## The rule this project is built around

**Face unlock can only add a way in. It can never take one away.**

- The PAM module returns *success* on a confident match and *ignore* for everything
  else: no match, timeout, camera busy, no faces enrolled, helper missing, crash.
  It never returns *failure*, so the stack always continues to Touch ID and the password.
- Every check is capped at a few seconds and then killed.
- It is installed in `/etc/pam.d/sudo_local`, the file Apple provides for local changes,
  so the system PAM files are left alone and macOS updates don't wipe it.
- It skips remote (SSH) sessions, so nobody can trigger your camera from elsewhere.
- `FACEUNLOCK_DISABLE=1` in the environment, or running `Support/uninstall.sh`, turns it off.

## What works today, and what doesn't

| Where | Status |
|---|---|
| `sudo` in Terminal | **v0.1** (PAM module, untested on hardware yet) |
| Other PAM prompts (`su`, `login` in Terminal) | Possible with the same module, not enabled by default |
| Lock screen (already logged in) | **Experimental, opt-in.** Types your Keychain-stored password after a face match. See [SECURITY.md](SECURITY.md) |
| Login window after restart | Not planned (FileVault needs the real password) |
| System dialogs (System Settings, installer) | Not planned. Those go through SecurityAgent, not PAM |

The lock screen is the hard part. Apple's only hook for it, authorization plugins, is
described by Apple's own developer support as effectively deprecated, and there are open
bugs where changing the lock-screen rule makes Touch ID unlock re-lock the screen. That
would break the rule above, so it is not shipped until it can be done without touching Touch ID.

## Components

- `FaceUnlockCore` (Swift): camera capture, face detection and landmarks (Apple Vision),
  blink liveness, face embedding (Core ML), template storage and matching.
- `faceunlock` (CLI): `enroll`, `list`, `remove`, `test`, `install-model`, and the
  `verify` command the PAM module calls.
- `pam_faceunlock.so` (C): a tiny PAM module that runs `faceunlock verify` with a timeout.
- `Face Unlock.app` (SwiftUI): a System Settings–style window with a Face ID–style setup
  ring, a recognition test, strictness and blink settings, and a menu bar item. Every change
  goes through the standard macOS administrator prompt; the app never runs as root.

## Screenshots

<p>
  <img src="docs/screenshots/main-window.png" width="380" alt="Face Unlock main window">
  <img src="docs/screenshots/setup-intro.png" width="380" alt="Set Up Face Unlock sheet">
</p>

## Install (sudo only)

Requires macOS 14 or later and Xcode (the app uses SwiftUI macros that the Command Line Tools alone don’t include).

```bash
git clone https://github.com/louischarlesgendron-pixel/faceid && cd faceid
sudo ./Support/install.sh
open "/Applications/Face Unlock.app"
```

In the app: choose a face model (see docs/MODELS.md), set up your face, test it, then turn on
**sudo in Terminal**. Everything is also available from the command line:

```bash
sudo /usr/local/libexec/faceunlock install-model /path/to/FaceEmbedding.mlpackage
sudo /usr/local/libexec/faceunlock enroll --label "Desk, daylight"
sudo /usr/local/libexec/faceunlock test
sudo /usr/local/libexec/faceunlock enable-sudo
```

Keep the first Terminal window open and test `sudo -k; sudo true` in a new window before
closing it. If anything is wrong, `sudo ./Support/uninstall.sh` puts things back.

Enroll more than once (glasses on and off, different lighting) to cut false rejects.
Adding or removing a face always needs `sudo`, so it needs your password or Touch ID.

### Camera permission

`sudo` runs inside Terminal (or iTerm, etc.), so macOS asks *that app* for camera access the
first time. Allow it in System Settings > Privacy & Security > Camera.

## Face model

Apple's Vision framework finds faces but does not tell people apart. Identity needs a
face-embedding model. `./Support/get-model.sh` downloads OpenCV's Apache-2.0 SFace model and
converts it to Core ML. See [docs/MODELS.md](docs/MODELS.md).

For development only, `FACEUNLOCK_ALLOW_DEV_EMBEDDER=1 sudo -E faceunlock enroll` uses
Apple's generic image feature print instead. It is not a face recognizer, and the PAM path
refuses to use it.

## Contributing

Issues and PRs welcome, especially: on-device testing across Mac models, a permissively
licensed face model, stronger liveness (head-turn challenge, IR cameras), and lock-screen
research that keeps Touch ID working.

## Licence

MIT. See [LICENSE](LICENSE).
