import AppKit
import CoreGraphics
import FaceUnlockCore
import Foundation
import os

/// Lock-screen helper (experimental). Runs in the user's session from a LaunchAgent.
///
/// It never touches the authorization database, so Touch ID, Apple Watch and the password
/// field keep working exactly as before. When the screen is locked and someone wakes it or
/// moves the mouse, it looks for the enrolled face (blink required). On a match it types the
/// stored password into the lock screen's password field and presses Return.
///
/// Safety rules:
/// - Never types while you're typing (any key press in the last 2 seconds cancels).
/// - Never attempts right after locking: the screen must have been locked for 5 seconds,
///   so locking and walking away doesn't immediately unlock again.
/// - If a typed password doesn't unlock the screen, it pauses itself and never retries
///   until you run setup again, so a changed password can't cause lockouts.
/// - Gives up after 8 seconds per attempt and waits 15 seconds before another.
final class LockAgent {
    static func runForever() -> Never {
        let agent = LockAgent()
        agent.start()
        RunLoop.main.run()
        exit(0)
    }

    private let log = Logger(subsystem: "dev.faceid.FaceUnlock", category: "lockagent")
    private let user = NSUserName()
    private let queue = DispatchQueue(label: "faceunlock.lockagent")
    private var lockedSince: Date?
    private var lastAttempt = Date.distantPast
    private var attempting = false
    private var timer: Timer?

    private func start() {
        log.info("lock agent started for \(self.user, privacy: .public)")
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.lockedSince = Date()
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.lockedSince = nil
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.consider(trigger: "display wake")
        }
        if ScreenLock.isLocked { lockedSince = Date() }
        // Poll for mouse movement while locked (wake notifications don't cover every case).
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if ScreenLock.isLocked {
                if self.lockedSince == nil { self.lockedSince = Date() }
                let moved = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
                if moved < 1.5 { self.consider(trigger: "mouse") }
            } else {
                self.lockedSince = nil
            }
        }
    }

    private func consider(trigger: String) {
        guard !attempting, ScreenLock.isLocked else { return }
        guard LockSettings.pausedReason == nil else { return }
        guard let since = lockedSince, Date().timeIntervalSince(since) > 5 else { return }
        guard Date().timeIntervalSince(lastAttempt) > 15 else { return }
        guard userIsNotTyping() else { return }
        guard AccessibilityPermission.isGranted else {
            log.error("no Accessibility permission; can't type at the lock screen")
            return
        }
        attempting = true
        lastAttempt = Date()
        log.info("attempt (\(trigger, privacy: .public))")
        queue.async { [weak self] in self?.attempt() }
    }

    private func attempt() {
        defer { DispatchQueue.main.async { self.attempting = false } }
        guard let password = LockKeychain.load(user: user) else {
            log.error("no stored password (or Keychain refused without a prompt)")
            return
        }
        let templates: [FaceTemplate]
        let embedder: CoreMLFaceEmbedder
        do {
            templates = try TemplateStore(user: user).load()
            embedder = try CoreMLFaceEmbedder()
        } catch {
            log.error("can't load faces or model: \(String(describing: error), privacy: .public)")
            return
        }
        var config = FaceUnlockConfig.load()
        config.requireBlink = true      // always, at the lock screen
        config.timeout = 8

        let outcome = FaceVerifier(config: config, embedder: embedder, templates: templates).run()
        guard case .match(let score) = outcome else {
            log.info("no match: \(String(describing: outcome), privacy: .public)")
            return
        }
        log.info("match \(score, privacy: .public)")

        // Re-check right before typing.
        guard ScreenLock.isLocked, userIsNotTyping() else { return }
        type(password)

        // Did it work? If not, pause for good: a wrong stored password must never be retried.
        Thread.sleep(forTimeInterval: 4)
        if ScreenLock.isLocked {
            LockSettings.pausedReason = "The saved password didn’t unlock your Mac. It may have changed. Set up lock screen unlock again to resume."
            log.error("typed password did not unlock; pausing")
        }
    }

    private func userIsNotTyping() -> Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 2
    }

    /// Types text with Unicode key events (independent of keyboard layout), then Return.
    private func type(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        for unit in text.utf16 {
            var u = unit
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { continue }
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        let returnKey: CGKeyCode = 36
        CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false)?.post(tap: .cghidEventTap)
    }
}
