import AppKit
import ApplicationServices
import Foundation
import LocalAuthentication
import OpenDirectory
import Security

/// Shared settings between the app and the lock-screen helper (same bundle, same defaults domain).
enum LockSettings {
    private static let defaults = UserDefaults.standard
    static let pausedKey = "lockUnlockPausedReason"

    /// Set by the helper when a typed password didn't unlock the screen. Cleared by re-running setup.
    static var pausedReason: String? {
        get { defaults.string(forKey: pausedKey) }
        set { defaults.set(newValue, forKey: pausedKey) }
    }

    /// True from just before the helper types until it knows the result, so a crash in between
    /// is noticed on the next start instead of retrying a password that may be wrong.
    static var typingUnresolved: Bool {
        get { defaults.bool(forKey: "lockUnlockTypingUnresolved") }
        set { defaults.set(newValue, forKey: "lockUnlockTypingUnresolved"); defaults.synchronize() }
    }

    enum StartMode: String, CaseIterable { case onLock = "lock", onWake = "wake", onTouch = "touch" }
    static let startModeKey = "lockUnlockStartMode"

    /// When the helper starts scanning by itself. Read fresh on every decision, so the app's
    /// change applies without restarting the helper.
    static var startMode: StartMode {
        get {
            defaults.synchronize()
            return defaults.string(forKey: startModeKey).flatMap(StartMode.init) ?? .onWake
        }
        set { defaults.set(newValue.rawValue, forKey: startModeKey) }
    }

    enum BadgeStyle: String, CaseIterable { case notch, center }
    static let badgeStyleKey = "lockBadgeStyle"

    /// Where the lock screen badge appears. Read each time the badge is shown.
    static var badgeStyle: BadgeStyle {
        get {
            defaults.synchronize()
            return defaults.string(forKey: badgeStyleKey).flatMap(BadgeStyle.init) ?? .notch
        }
        set { defaults.set(newValue.rawValue, forKey: badgeStyleKey) }
    }
}

/// The Mac login password, kept in the login keychain. Only this app can read it without a prompt.
enum LockKeychain {
    static let service = "dev.faceid.FaceUnlock.lockscreen"

    static func save(_ password: String, user: String) throws {
        delete(user: user)
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
            kSecAttrLabel as String: "Face Unlock (lock screen)",
            kSecValueData as String: Data(password.utf8),
        ]
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func load(user: String) -> String? {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            // Never show a Keychain prompt at the lock screen; fail instead.
            kSecUseAuthenticationContext as String: context,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Is a password saved? Doesn't read it.
    static func exists(user: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess
    }

    static func delete(user: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: user,
        ]
        SecItemDelete(query as CFDictionary)
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
        }
    }
}

/// Checks a password against the account without logging anything in.
enum PasswordCheck {
    static func verify(user: String, password: String) -> Bool {
        guard let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication)),
              let record = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil) else { return false }
        return (try? record.verifyPassword(password)) != nil
    }
}

/// Accessibility permission is what lets the helper type at the lock screen.
enum AccessibilityPermission {
    static var isGranted: Bool { AXIsProcessTrusted() }

    static func request() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

/// Installs the per-user LaunchAgent that runs the helper in the logged-in session.
enum LockAgentInstaller {
    static let label = "dev.faceid.FaceUnlock.lockagent"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    static func install() throws {
        guard let exe = Bundle.main.executablePath else { throw Failure("Can't find the app's executable.") }
        guard exe.hasPrefix("/Applications/") else {
            throw Failure("Move Face Unlock to the Applications folder first, so the helper can't be swapped by another app.")
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe, "--lock-agent"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        let dir = plistURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL, options: [.atomic])
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        let rc = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
        guard rc == 0 else { throw Failure("launchctl couldn't start the helper (exit \(rc)).") }
    }

    static func remove() {
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}

/// Is the screen locked right now?
enum ScreenLock {
    static var isLocked: Bool { flag("CGSSessionScreenIsLocked", in: session) }

    /// Locked, and this account is the one on screen. False after fast user switching, when
    /// the visible login screen belongs to somebody else.
    static var isLockedOnScreen: Bool {
        let s = session
        return flag("CGSSessionScreenIsLocked", in: s) && flag(kCGSessionOnConsoleKey as String, in: s)
    }

    private static var session: [String: Any] { CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:] }

    private static func flag(_ key: String, in s: [String: Any]) -> Bool {
        (s[key] as? Bool) ?? ((s[key] as? Int) == 1)
    }
}
