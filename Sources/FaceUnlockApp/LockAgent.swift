import AppKit
import AVFoundation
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
/// - Starts by itself only when the display wakes after sleeping while locked (lid open,
///   display sleep), and then keeps trying for at most 30 seconds. A lock with the display
///   still on (Ctrl-Cmd-Q at your desk) still needs a touch, click or modifier key after 5 s.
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
    private var lastSkipReason: String?
    /// The display slept at some point since this lock began, so a wake means someone came back.
    private var sleptWhileLocked = false
    private var displayWasAsleep = false
    private var lastSleepAt = Date.distantPast
    /// While set and in the future, retry right away after each attempt (no touch needed).
    private var wakeScanUntil: Date?
    private static let wakeScanDuration: TimeInterval = 30
    /// When macOS last reported an unlock. Written on main, read on `queue`.
    private let unlockLock = NSLock()
    private var _lastUnlockAt = Date.distantPast
    private var lastUnlockAt: Date {
        get { unlockLock.lock(); defer { unlockLock.unlock() }; return _lastUnlockAt }
        set { unlockLock.lock(); _lastUnlockAt = newValue; unlockLock.unlock() }
    }

    private func start() {
        log.notice("lock agent started for \(self.user, privacy: .public); camera: \(Self.cameraStatus, privacy: .public), accessibility: \(AccessibilityPermission.isGranted ? "granted" : "missing", privacy: .public)")
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lockedSince = Date()
            // Closing the lid can deliver the lock after the sleep, so count any sleep since the last unlock.
            self.sleptWhileLocked = Self.displayAsleep || self.lastSleepAt > self.lastUnlockAt
            self.log.notice("screen locked (notification)\(self.sleptWhileLocked ? ", display asleep" : "", privacy: .public)")
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.log.notice("screen unlocked (notification)")
            self?.lastUnlockAt = Date()
            self?.lockedSince = nil
            self?.lastSkipReason = nil
            self?.sleptWhileLocked = false
            self?.wakeScanUntil = nil
        }
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.lastSleepAt = Date()
                if ScreenLock.isLocked { self?.sleptWhileLocked = true }
            }
        }
        wnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.woke("display woke")
        }
        wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.woke("Mac woke from sleep")
        }
        if ScreenLock.isLocked { lockedSince = Date() }
        // Poll for activity while locked (wake notifications don't cover every case).
        // Key presses are left out on purpose: they mean you're typing your password.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Lid open and display wake don't always send a notification to a background
            // helper, so also watch the display's sleep state directly.
            let asleep = Self.displayAsleep
            defer { self.displayWasAsleep = asleep }
            if asleep { self.lastSleepAt = Date() }
            if ScreenLock.isLocked {
                if self.lockedSince == nil { self.lockedSince = Date() }
                if asleep { self.sleptWhileLocked = true }
                if self.displayWasAsleep && !asleep { self.woke("display woke (poll)") }
                if let until = self.wakeScanUntil {
                    if !self.userIsNotTyping() {
                        self.log.notice("stopped scanning after wake: you started typing")
                        self.wakeScanUntil = nil
                    } else if Date() > until {
                        self.log.notice("stopped scanning: 30 seconds after wake without a match")
                        self.wakeScanUntil = nil
                    } else if !self.attempting {
                        self.consider(trigger: "retry after wake", wakeScan: true)
                        return
                    }
                }
                if let trigger = Self.recentActivity() { self.consider(trigger: trigger) }
            } else {
                self.lockedSince = nil
                self.wakeScanUntil = nil
            }
        }
    }

    private static let activityTypes: [(CGEventType, String)] = [
        (.mouseMoved, "mouse"), (.leftMouseDown, "click"), (.rightMouseDown, "click"),
        (.scrollWheel, "scroll or trackpad"), (.flagsChanged, "modifier key"),
    ]

    private static func recentActivity() -> String? {
        activityTypes.first { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0.0) < 1.5 }?.1
    }

    static var displayAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    /// The display or the Mac woke up while locked: scan without waiting for a touch.
    private func woke(_ trigger: String) {
        guard ScreenLock.isLocked else { return }
        guard LockSettings.startMode == .onWake else {
            log.notice("\(trigger, privacy: .public): not scanning, set to start only when you touch the Mac")
            return
        }
        guard sleptWhileLocked else {
            log.notice("\(trigger, privacy: .public): not scanning, the display didn't sleep since the lock")
            return
        }
        if wakeScanUntil == nil { log.notice("\(trigger, privacy: .public): scanning for up to 30 seconds") }
        wakeScanUntil = Date().addingTimeInterval(Self.wakeScanDuration)
        consider(trigger: trigger, wakeScan: true)
    }

    private func consider(trigger: String, wakeScan: Bool = false) {
        if let reason = skipReason(wakeScan: wakeScan) {
            // Log each reason once per change, so a plain `log show` explains what happened
            // without a line every second.
            if reason != lastSkipReason { log.notice("not trying (\(trigger, privacy: .public)): \(reason, privacy: .public)") }
            lastSkipReason = reason
            return
        }
        lastSkipReason = nil
        attempting = true
        lastAttempt = Date()
        log.notice("attempt (\(trigger, privacy: .public))")
        queue.async { [weak self] in self?.attempt() }
    }

    private func skipReason(wakeScan: Bool) -> String? {
        if attempting { return "an attempt is already running" }
        if !ScreenLock.isLocked { return "screen is not locked" }
        if let paused = LockSettings.pausedReason { return "paused: \(paused)" }
        guard let since = lockedSince else { return "lock time unknown" }
        // After a wake the display has been asleep since the lock, so neither wait applies.
        if !wakeScan {
            if Date().timeIntervalSince(since) <= 5 { return "locked less than 5 seconds ago" }
            if Date().timeIntervalSince(lastAttempt) <= 15 { return "waiting 15 seconds after the last attempt" }
        }
        if !userIsNotTyping() { return "you were typing" }
        if !AccessibilityPermission.isGranted { return "no Accessibility permission, so it can't type at the lock screen" }
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
            return "no camera permission (\(Self.cameraStatus)). Open Face Unlock and run Test Recognition to grant it"
        }
        return nil
    }

    static var cameraStatus: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return "granted"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked yet"
        @unknown default: return "unknown"
        }
    }

    private func attempt() {
        defer { DispatchQueue.main.async { self.attempting = false } }
        guard let password = LockKeychain.load(user: user) else {
            log.error("attempt stopped: no stored password, or the Keychain refused without a prompt")
            return
        }
        let templates: [FaceTemplate]
        let embedder: CoreMLFaceEmbedder
        do {
            templates = try TemplateStore(user: user).load()
            embedder = try CoreMLFaceEmbedder()
        } catch {
            log.error("attempt stopped: can't load faces or model: \(String(describing: error), privacy: .public)")
            return
        }
        var config = FaceUnlockConfig.load()
        config.requireBlink = true      // always, at the lock screen
        config.timeout = 8

        let outcome = FaceVerifier(config: config, embedder: embedder, templates: templates).run()
        guard case .match(let score) = outcome else {
            log.notice("attempt ended without a match: \(String(describing: outcome), privacy: .public)")
            return
        }
        log.notice("face matched (score \(score, privacy: .public))")

        // Re-check right before typing.
        guard ScreenLock.isLocked, userIsNotTyping() else {
            log.notice("not typing: the screen was unlocked or you started typing")
            return
        }
        log.notice("typing the saved password")
        let unlockBefore = lastUnlockAt
        let typingStarted = Date()
        type(password)
        let typingEnded = Date()

        // Did it work? If not, pause for good: a wrong stored password must never be retried.
        Thread.sleep(forTimeInterval: 4)
        let unlockedAt = lastUnlockAt
        if ScreenLock.isLocked {
            LockSettings.pausedReason = "The saved password didn’t unlock your Mac. It may have changed. Set up lock screen unlock again to resume."
            log.error("typed password did not unlock; pausing")
        } else if unlockedAt == unlockBefore {
            log.notice("unlocked, but macOS sent no unlock notification, so the method is unknown")
        } else if unlockedAt < typingStarted {
            log.notice("unlocked by something else (Touch ID, Apple Watch or you) before typing started")
        } else if unlockedAt < typingEnded {
            log.notice("unlocked by something else (Touch ID, Apple Watch or you) while typing")
        } else {
            let ms = Int(unlockedAt.timeIntervalSince(typingEnded) * 1000)
            // loginwindow confirms the method in its own log: "Screen unlock succeeded using password".
            log.notice("unlocked \(ms, privacy: .public) ms after the typed password was entered")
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
