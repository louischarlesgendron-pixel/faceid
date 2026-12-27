import AppKit
import Foundation

// One binary, two roles: the settings app, or the lock-screen helper that the
// LaunchAgent starts with --lock-agent. Sharing the app bundle means macOS keeps
// one camera permission, one Accessibility permission and one Keychain identity.
if CommandLine.arguments.contains("--preview-lock-badge") {
    // Shows the lock screen badge for a few seconds, for checking how it looks.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let badge = LockIndicator()
    let fail = CommandLine.arguments.contains("--fail")
    badge.show(.scanning)
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { badge.show(fail ? .failed : .matched) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
    app.run()
} else if CommandLine.arguments.contains("--lock-agent") {
    LockAgent.runForever()
} else {
    FaceUnlockApp.main()
}
