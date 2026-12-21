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
| Remote sessions are skipped | Prevents an SSH attacker from using your face at the desk to get root |
| Exactly one face must be visible | Avoids matching you while someone else is at the keyboard |
| Several consecutive matching frames + blink | Single-frame flukes and still photos are rejected |
| Hard timeout (default 4 s, max 10 s) | A hung camera never stalls the prompt |
| Dev embedder can't be used by the PAM path | The insecure fallback can't silently become your auth |

## Things still to harden

- Templates are stored as plain embeddings. They are root-only, but encrypting them with a
  key in the System keychain would help against disk theft without FileVault.
- Add a configurable "face + password" mode for people who want face as a second factor
  rather than an alternative.
- Rate-limit attempts and log every face success to the unified log for review.

## Reporting a vulnerability

Please open a private security advisory on the GitHub repository rather than a public issue.
