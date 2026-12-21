import Foundation

// One binary, two roles: the settings app, or the lock-screen helper that the
// LaunchAgent starts with --lock-agent. Sharing the app bundle means macOS keeps
// one camera permission, one Accessibility permission and one Keychain identity.
if CommandLine.arguments.contains("--lock-agent") {
    LockAgent.runForever()
} else {
    FaceUnlockApp.main()
}
