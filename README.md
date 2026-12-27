<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/banner-dark.svg">
    <img src="docs/brand/banner-light.svg" alt="Face Unlock: unlock your Mac with a look" width="100%">
  </picture>
</p>

<p align="center">
  Face unlock for any Mac with a camera. Open the lid, press the power button or wake the
  screen, look at the camera, and you're in. It runs entirely on your Mac.
</p>

<p align="center">
  <b>Apple silicon</b> · <b>macOS 14 or later</b> · <b>MIT licensed</b>
</p>

---

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/louischarlesgendron-pixel/faceid/main/install.sh | bash
```

This downloads the latest release, checks its SHA-256 checksum, installs it and opens the
app. macOS asks for your password once. Nothing is switched on until you choose to in the
app. Run the same command again to update. After an update, macOS may ask you to allow camera and Accessibility
access again; the app shows a button for it.

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/louischarlesgendron-pixel/faceid/main/uninstall.sh | bash
```

This removes everything: the app, the helper, the lock screen helper and its saved password,
the `sudo` setting and all face data. Your Mac goes back to Touch ID and your password.

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/steps-dark.svg">
  <img src="docs/brand/steps-light.svg" alt="1. Lock or wake. 2. Look. 3. You're in." width="100%">
</picture>

While it looks for you, a small Face ID–style badge appears on the lock screen. It turns into
a green check when it recognizes you.

| | |
|---|---|
| 🔓 **Lock screen** | Opt-in. After a match it types your password, stored in your login Keychain, into the lock screen. Touch ID and typing your password keep working as before. |
| ⌨️ **`sudo` in Terminal** | Opt-in. A small PAM module tries your face first, then asks you to approve the command. Otherwise it falls back to Touch ID and your password. |
| 👁️ **Blink check** | On by default. A still photo of you isn't enough on its own. |
| 🔒 **On-device** | The camera, the face data and the matching never leave your Mac. Face data is stored in `/var/db/macfaceunlock` and only root can write to it. |
| 🪶 **Light** | While you're logged in, the helper does nothing. The camera runs only during a scan, and recognition takes about a second. |

## Screenshots

<p align="center">
  <img src="docs/screenshots/setup-intro.png" width="380" alt="Set Up Face Unlock">
  <img src="docs/screenshots/lock-settings.png" width="380" alt="Face Unlock settings">
</p>

## Read this before you turn it on

A normal webcam is a 2D camera. Apple's Face ID has a depth sensor and runs its check in the
Secure Enclave; this project has neither. A good enough photo or video of you can fool it.
The blink check stops a still photo, not a video replay. Treat face unlock as a
**convenience**, about as strong as a short PIN that someone could photograph. Don't use it on
a Mac that holds anything you wouldn't protect with a 4-digit PIN. See [SECURITY.md](SECURITY.md).

**The rule this project is built around: face unlock can only add a way in. It never takes one away.**

- The PAM module returns *success* on a confident match and *ignore* for everything else: no
  match, timeout, camera busy, no faces, crash. `sudo` always moves on to Touch ID and your
  password.
- `sudo` uses `/etc/pam.d/sudo_local`, the file Apple provides for local changes. The system
  PAM files are never touched, and macOS updates leave it alone.
- The lock screen helper never changes the authorization database. If the saved password ever
  stops working, it switches itself off rather than retry. After 5 scans in a row that don't
  match, it waits until you unlock with Touch ID or your password.
- It doesn't run in remote (SSH) sessions, so nobody can turn on your camera from elsewhere.

## Build from source

You need Xcode (for SwiftUI) and Python with `coremltools` (for the face model).

```bash
git clone https://github.com/louischarlesgendron-pixel/faceid && cd faceid
./Support/get-model.sh            # downloads and converts the SFace model
sudo ./Support/install.sh         # builds and installs the app, helper and PAM module
sudo /usr/local/libexec/faceunlock install-model build/FaceEmbedding.mlpackage
open "/Applications/Face Unlock.app"
```

`./Support/make-release.sh` builds the same package that the one-command installer downloads.

Everything in the app also works from the command line:

```bash
sudo /usr/local/libexec/faceunlock enroll --label "Desk, daylight"
sudo /usr/local/libexec/faceunlock test
sudo /usr/local/libexec/faceunlock enable-sudo
```

## Components

- **`FaceUnlockCore`** (Swift): camera capture, face detection and landmarks (Apple Vision),
  blink check, face embedding (Core ML), template storage and matching.
- **`faceunlock`** (CLI): `enroll`, `list`, `remove`, `test`, `install-model`, and `verify`,
  which the PAM module calls.
- **`pam_faceunlock.so`** (C): a tiny PAM module that runs `faceunlock verify` with a timeout.
- **`Face Unlock.app`** (SwiftUI): the settings window, with a Face ID–style setup ring and a
  recognition test. With `--lock-agent`, the same app runs as the lock screen helper. Every
  change goes through the standard macOS administrator prompt, and the app never runs as root.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/MODELS.md](docs/MODELS.md).

## Credits

Face recognition uses OpenCV Zoo's [SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface)
model (Apache 2.0), converted to Core ML. Face detection uses Apple's Vision framework.

Not affiliated with Apple. Face ID is a trademark of Apple Inc.

## Contributing

Issues and pull requests are welcome. Especially useful:

- testing on different Mac models and cameras
- stronger liveness checks, such as a head-turn challenge or IR cameras
- scores from people who aren't enrolled, to tune the thresholds

## Licence

MIT. See [LICENSE](LICENSE).
