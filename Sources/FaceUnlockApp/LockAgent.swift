import AppKit
import AVFoundation
import CoreGraphics
import FaceUnlockCore
import Foundation
import os

/// Lock-screen helper (experimental). Runs in the user's session from a LaunchAgent.
///
/// It never touches the authorization database, so Touch ID, Apple Watch and the password
/// field keep working exactly as before. When the screen is locked and you wake it or touch
/// the Mac, it looks for the enrolled face (plus a blink if "Require a blink" is on). On a match it types the stored
/// password into the lock screen's password field and presses Return.
///
/// Safety rules:
/// - Scans only while the screen is locked right now, re-checked on every camera frame. The
///   camera stops the moment the screen unlocks (for example within the "require password
///   after N minutes" grace period, when macOS unlocks by itself).
/// - Never types within 2 seconds of a key press, and clears the password field first.
/// - Starts by itself when the display wakes after sleeping while locked (lid open, display
///   sleep) and keeps trying for at most 30 seconds. A lock with the display still on (power
///   button, Ctrl-Cmd-Q) only starts a scan by itself with "When the screen locks or wakes"
///   (a 10-second scan after 1 second); otherwise it waits 5 seconds and needs a touch.
/// - Checks before every single key that the screen is still locked and this account is on
///   screen, and stops at once if not, so the password can't spill into another app.
/// - If the saved password is wrong, it pauses itself until you run setup again, so a changed
///   password can't cause lockouts.
/// - After 5 scans in a row that saw a face but no match, it stops until you unlock another way.
final class LockAgent {
    static func runForever() -> Never {
        // Background-only, so it can draw the lock screen badge without counting as the running
        // copy of Face Unlock: otherwise opening the app just activates this helper.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let opener = SettingsOpener()
        app.delegate = opener
        let agent = LockAgent()
        agent.start()
        app.run()
        withExtendedLifetime(opener) {}
        exit(0)
    }

    /// macOS treats this helper as the running copy of Face Unlock (same app bundle), so opening
    /// the app from Finder, the Dock or Spotlight reaches the helper instead of starting the
    /// settings window. Pass it on: start a separate settings instance, or bring the existing
    /// one forward.
    private final class SettingsOpener: NSObject, NSApplicationDelegate {
        func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
            openSettings(); return false
        }

        func application(_ application: NSApplication, open urls: [URL]) { openSettings() }

        private func openSettings() {
            let me = ProcessInfo.processInfo.processIdentifier
            if let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .first(where: { $0.processIdentifier != me && $0.activationPolicy == .regular }) {
                other.activate()
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        }
    }

    private let log = Logger(subsystem: "dev.faceid.FaceUnlock", category: "lockagent")
    private let user = NSUserName()
    private let queue = DispatchQueue(label: "faceunlock.lockagent", qos: .userInteractive)
    private let scanner = LockScanner()
    private let indicator = LockIndicator()
    private var activity: NSObjectProtocol?
    private var timer: Timer?

    // Main-thread state.
    private var lockedSince: Date?
    private var lastAttempt = Date.distantPast
    private var attempting = false
    private var lastSkipReason: String?
    /// Scans since the last unlock that saw a face and didn't match it.
    private var failedScans = 0
    private static let maxFailedScans = 5
    /// Times in a row a correct saved password was typed without unlocking. Used on `queue`.
    private var failedTyping = 0
    /// The display slept at some point since this lock began, so a wake means someone came back.
    private var sleptWhileLocked = false
    private var displayWasAsleep = false
    private var lastSleepAt = Date.distantPast
    /// While set and in the future, keep scanning with no touch needed.
    private var wakeScanUntil: Date?
    private static let wakeScanDuration: TimeInterval = 30
    private static let touchScanDuration: TimeInterval = 8

    /// When macOS last reported an unlock. Written on main, read on `queue`.
    private let unlockLock = NSLock()
    private var _lastUnlockAt = Date.distantPast
    private var lastUnlockAt: Date {
        get { unlockLock.lock(); defer { unlockLock.unlock() }; return _lastUnlockAt }
        set { unlockLock.lock(); _lastUnlockAt = newValue; unlockLock.unlock() }
    }

    private func start() {
        log.notice("lock agent started for \(self.user, privacy: .public); camera: \(Self.cameraStatus, privacy: .public), accessibility: \(AccessibilityPermission.isGranted ? "granted" : "missing", privacy: .public), start: \(LockSettings.startMode.rawValue, privacy: .public)")
        scanner.prepare()
        indicator.prepare()
        // The helper stopped right after typing last time: make sure the password is right.
        if LockSettings.typingUnresolved { queue.async { [weak self] in self?.pauseIfPasswordIsWrong() } }

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lockedSince = Date()
            // Closing the lid can deliver the lock after the sleep, so count any sleep since the last unlock.
            self.sleptWhileLocked = Self.displayAsleep || self.lastSleepAt > self.lastUnlockAt
            self.log.notice("screen locked (notification)\(self.sleptWhileLocked ? ", display asleep" : "", privacy: .public)")
            self.startWatching()
            if !self.sleptWhileLocked { self.lockedWithDisplayOn() }
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.log.notice("screen unlocked (notification)")
            self.lastUnlockAt = Date()
            self.lockedSince = nil
            self.lastSkipReason = nil
            self.failedScans = 0
            self.sleptWhileLocked = false
            self.wakeScanUntil = nil
            self.stopWatching()
            self.indicator.hide(after: 0.8)   // let the green check be seen
        }
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                self.lastSleepAt = Date()
                if ScreenLock.isLocked { self.sleptWhileLocked = true }
                self.log.notice("\(note.name == NSWorkspace.willSleepNotification ? "Mac going to sleep" : "display slept", privacy: .public) (notification)")
            }
        }
        wnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            if ScreenLock.isLocked { self?.startWatching() }
            self?.woke("display woke (notification)")
        }
        wnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            if ScreenLock.isLocked { self?.startWatching() }
            self?.woke("Mac woke from sleep (notification)")
        }
        displayWasAsleep = Self.displayAsleep
        if ScreenLock.isLocked { lockedSince = Date(); startWatching() }
    }

    /// While locked only: poll 4 times a second and opt out of App Nap, because a background
    /// helper's timers get delayed and display-wake notifications don't always arrive. While
    /// unlocked nothing runs; the helper just waits for the lock notification.
    private func startWatching() {
        guard timer == nil else { return }
        displayWasAsleep = Self.displayAsleep
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Watch for lock screen wake for Face Unlock")
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
        log.notice("watching for wake (screen locked)")
    }

    private func stopWatching() {
        guard let t = timer else { return }
        t.invalidate()
        timer = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        log.notice("stopped watching (screen unlocked)")
    }

    private func tick() {
        let asleep = Self.displayAsleep
        defer { displayWasAsleep = asleep }
        if asleep != displayWasAsleep { log.notice("display \(asleep ? "asleep" : "awake", privacy: .public) (poll)") }
        if asleep { lastSleepAt = Date() }

        guard ScreenLock.isLocked else {
            lockedSince = nil
            wakeScanUntil = nil
            failedScans = 0
            // Unlocked with no notification: stop once nothing is running.
            if !attempting { stopWatching() }
            return
        }
        if lockedSince == nil { lockedSince = Date() }
        if asleep { sleptWhileLocked = true }
        if displayWasAsleep && !asleep { woke("display woke (poll)") }

        if let until = wakeScanUntil {
            if Date() > until {
                log.notice("stopped scanning: 30 seconds after wake without a match")
                wakeScanUntil = nil
            } else if !attempting {
                consider(trigger: "retry after wake", wakeScan: true)
            }
            return
        }
        if let trigger = Self.recentActivity() { consider(trigger: trigger) }
    }

    static var displayAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    private static let activityTypes: [(CGEventType, String)] = [
        (.mouseMoved, "mouse"), (.leftMouseDown, "click"), (.rightMouseDown, "click"),
        (.scrollWheel, "scroll or trackpad"), (.flagsChanged, "modifier key"),
    ]

    private static func recentActivity() -> String? {
        activityTypes.first { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0.0) < 1 }?.1
    }

    private static let displayOnScanDuration: TimeInterval = 10

    /// Locked with the display still on (power button or Ctrl-Cmd-Q): scan briefly right away,
    /// so the lock screen can be opened with a look without touching anything.
    private func lockedWithDisplayOn() {
        guard LockSettings.startMode == .onLock else {
            log.notice("locked with the display on: waiting for a touch after 5 seconds")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, ScreenLock.isLocked, !Self.displayAsleep, self.wakeScanUntil == nil else { return }
            self.log.notice("locked with the display on: scanning for up to 10 seconds")
            self.wakeScanUntil = Date().addingTimeInterval(Self.displayOnScanDuration)
            self.consider(trigger: "locked with the display on", wakeScan: true)
        }
    }

    /// The display or the Mac woke up while locked: scan without waiting for a touch.
    private func woke(_ trigger: String) {
        guard LockSettings.startMode != .onTouch else {
            log.notice("\(trigger, privacy: .public): not scanning, set to start only when you touch the Mac")
            return
        }
        // Within the "require password after N minutes" grace period macOS reports a lock and
        // then unlocks a moment after waking. Give it a beat, then check the lock right now.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            guard ScreenLock.isLocked else {
                self.log.notice("\(trigger, privacy: .public): screen isn't locked, not scanning")
                return
            }
            guard self.sleptWhileLocked else {
                self.log.notice("\(trigger, privacy: .public): not scanning, the display didn't sleep since the lock")
                return
            }
            if self.wakeScanUntil == nil { self.log.notice("\(trigger, privacy: .public): scanning for up to 30 seconds") }
            self.wakeScanUntil = Date().addingTimeInterval(Self.wakeScanDuration)
            self.consider(trigger: trigger, wakeScan: true)
        }
    }

    private func consider(trigger: String, wakeScan: Bool = false) {
        if let reason = skipReason(wakeScan: wakeScan) {
            // Log each reason once per change, so a plain `log show` explains what happened
            // without a line every tick.
            if reason != lastSkipReason { log.notice("not trying (\(trigger, privacy: .public)): \(reason, privacy: .public)") }
            lastSkipReason = reason
            return
        }
        lastSkipReason = nil
        attempting = true
        lastAttempt = Date()
        let triggeredAt = Date()
        let timeout = wakeScan ? max(1, (wakeScanUntil ?? triggeredAt).timeIntervalSince(triggeredAt)) : Self.touchScanDuration
        log.notice("attempt (\(trigger, privacy: .public))")
        indicator.show(.scanning)
        queue.async { [weak self] in self?.attempt(triggeredAt: triggeredAt, timeout: timeout) }
    }

    private func skipReason(wakeScan: Bool) -> String? {
        if attempting { return "an attempt is already running" }
        if !ScreenLock.isLocked { return "screen is not locked" }
        if !ScreenLock.isLockedOnScreen { return "another account is on screen" }
        if failedScans >= Self.maxFailedScans { return "\(failedScans) scans in a row didn't match. Unlock with Touch ID or your password first" }
        if let paused = LockSettings.pausedReason { return "paused: \(paused)" }
        guard let since = lockedSince else { return "lock time unknown" }
        // After a wake the display has been asleep since the lock, so neither wait applies.
        if !wakeScan {
            if Date().timeIntervalSince(since) <= 5 { return "locked less than 5 seconds ago" }
            if Date().timeIntervalSince(lastAttempt) <= 3 { return "waiting 3 seconds after the last attempt" }
        }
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

    private func attempt(triggeredAt: Date, timeout: TimeInterval) {
        defer { DispatchQueue.main.async { self.attempting = false } }
        guard LockKeychain.exists(user: user) else {
            log.error("attempt stopped: no stored password")
            DispatchQueue.main.async { self.indicator.hide() }
            return
        }
        let config = FaceUnlockConfig.load()
        let (outcome, timings) = scanner.scan(
            user: user, threshold: config.matchThreshold, // Without a blink, ask for one more matching frame as a small extra guard.
            requiredFrames: config.requireBlink ? 2 : 3,
            requireBlink: config.requireBlink, timeout: timeout,
            triggeredAt: triggeredAt,
            shouldContinue: { ScreenLock.isLockedOnScreen ? nil : "the screen was unlocked or another account is on screen" })
        log.notice("scan: \(outcome.description, privacy: .public); \(timings.description, privacy: .public)")
        guard case .match = outcome else {
            DispatchQueue.main.async {
                if case .noMatch(_, _, let sawFace) = outcome {
                    if sawFace { self.failedScans += 1 }
                    self.indicator.show(.failed)
                } else { self.indicator.hide() }
            }
            return
        }
        DispatchQueue.main.async { self.indicator.show(.matched) }

        // Read only now that the face matched.
        guard let password = LockKeychain.load(user: user) else {
            log.error("not typing: the Keychain refused the saved password without a prompt")
            return
        }

        // Don't type over you: wait until no key has been pressed for 2 seconds and no modifier
        // is held (up to 4 s). A held Command would turn the password into shortcuts,
        // and the password field isn't ready while the display is still waking up.
        let waitUntil = Date().addingTimeInterval(4)
        while !(userIsNotTyping() && !Self.displayAsleep) && Date() < waitUntil && ScreenLock.isLockedOnScreen { Thread.sleep(forTimeInterval: 0.1) }
        guard ScreenLock.isLockedOnScreen else { log.notice("not typing: the screen was unlocked or another account is on screen"); return }
        guard userIsNotTyping() else { log.notice("not typing: you kept typing"); return }
        guard !Self.displayAsleep else { log.notice("not typing: the display is still asleep"); return }

        log.notice("typing the saved password")
        let unlockBefore = lastUnlockAt
        LockSettings.typingUnresolved = true
        let stillLocked = { [weak self] in ScreenLock.isLockedOnScreen && self?.lastUnlockAt == unlockBefore }
        guard clearPasswordField(while: stillLocked), type(password, while: stillLocked) else {
            // Return was not pressed, so nothing was submitted.
            LockSettings.typingUnresolved = false
            log.notice("stopped typing: the screen was unlocked by something else (Touch ID, Apple Watch or you)")
            return
        }
        let typingEnded = Date()

        // Did it work? A wrong stored password must never be retried.
        let checkUntil = Date().addingTimeInterval(4)
        while ScreenLock.isLocked && Date() < checkUntil { Thread.sleep(forTimeInterval: 0.1) }
        Thread.sleep(forTimeInterval: 0.3)   // let the unlock notification arrive
        let unlockedAt = lastUnlockAt
        if ScreenLock.isLocked {
            failedTyping += 1
            // The password can be right and still not land, for example when a key press mixes in.
            // Allow that once, then pause.
            if pauseIfPasswordIsWrong() { return }
            if failedTyping >= 2 { pause() } else { log.error("the saved password is right but didn't unlock the screen") }
            return
        }
        failedTyping = 0
        if unlockedAt.timeIntervalSince(typingEnded) > 1 || unlockedAt == unlockBefore {
            // Slow enough that you may have unlocked with Touch ID after a wrong password.
            if pauseIfPasswordIsWrong() { return }
        }
        LockSettings.typingUnresolved = false
        if unlockedAt == unlockBefore {
            log.notice("unlocked, but macOS sent no unlock notification, so the method is unknown")
        } else {
            // loginwindow confirms the method in its own log: "Screen unlock succeeded using password".
            // Rounded: an exact time would give away the password's length.
            let seconds = (unlockedAt.timeIntervalSince(triggeredAt) * 2).rounded() / 2
            log.notice("unlocked after the typed password, about \(String(format: "%.1f", seconds), privacy: .public)s after the trigger")
        }
    }

    private func pause() {
        LockSettings.pausedReason = "The saved password didn’t unlock your Mac. It may have changed. Set up lock screen unlock again to resume."
        LockSettings.typingUnresolved = false
        log.error("typed password did not unlock; pausing")
    }

    /// Asks macOS whether the saved password is still right, once, and pauses if it isn't.
    @discardableResult
    private func pauseIfPasswordIsWrong() -> Bool {
        // No password to check (the Keychain refused, or setup removed it): nothing to conclude.
        guard let password = LockKeychain.load(user: user) else {
            LockSettings.typingUnresolved = false
            return false
        }
        if PasswordCheck.verify(user: user, password: password) {
            LockSettings.typingUnresolved = false
            return false
        }
        pause()
        return true
    }

    private func userIsNotTyping() -> Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 2
            && CGEventSource.flagsState(.combinedSessionState)
                .isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate, .maskShift])
    }

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags = [], source: CGEventSource?) {
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags; up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// A key pressed to wake the screen can leave a character in the field; remove it so the
    /// typed password isn't appended to it (which would fail and pause Face Unlock).
    /// Returns false, without finishing, as soon as `stillLocked` is false.
    private func clearPasswordField(while stillLocked: () -> Bool) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard stillLocked() else { return false }
        postKey(0, flags: .maskCommand, source: source)   // Cmd-A
        usleep(12_000)
        guard stillLocked() else { return false }
        postKey(51, source: source)                       // Delete
        usleep(12_000)
        return true
    }

    /// Types text with Unicode key events (independent of keyboard layout), then Return.
    /// Returns false, without pressing Return, as soon as `stillLocked` is false.
    private func type(_ text: String, while stillLocked: () -> Bool) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        for unit in text.utf16 {
            guard stillLocked() else { return false }
            var u = unit
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { continue }
            down.flags = []; up.flags = []
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        guard stillLocked() else { return false }
        postKey(36, source: source)   // Return
        return true
    }
}
