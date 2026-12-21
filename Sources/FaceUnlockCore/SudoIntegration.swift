import Foundation

/// Reads and edits /etc/pam.d/sudo_local, the file Apple provides for local sudo
/// changes (macOS 14+). Editing requires root; reading does not.
public enum SudoIntegration {
    public static let sudoLocal = "/etc/pam.d/sudo_local"
    public static let template = "/etc/pam.d/sudo_local.template"
    public static let modulePath = "/usr/local/lib/pam/pam_faceunlock.so"
    static let line = "auth       sufficient     \(modulePath) timeout=4"

    public static var isEnabled: Bool {
        let text = (try? String(contentsOfFile: sudoLocal, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").contains { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            return !l.hasPrefix("#") && l.contains("pam_faceunlock.so")
        }
    }

    /// Is Touch ID enabled for sudo (pam_tid in sudo_local)? Shown in the UI for context.
    public static var touchIDEnabled: Bool {
        let text = (try? String(contentsOfFile: sudoLocal, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").contains { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            return !l.hasPrefix("#") && l.contains("pam_tid.so")
        }
    }

    public static var moduleInstalled: Bool { FileManager.default.fileExists(atPath: modulePath) }

    public static func enable() throws {
        guard !isEnabled else { return }
        guard moduleInstalled else { throw Failure.moduleMissing }
        var lines = existingLines()
        try backup()
        // Face goes first: a match skips the rest, anything else falls through to Touch ID and password.
        lines.insert(line, at: lines.firstIndex(where: { !$0.hasPrefix("#") && !$0.isEmpty }) ?? lines.endIndex)
        try write(lines)
    }

    public static func disable() throws {
        guard isEnabled else { return }
        try backup()
        try write(existingLines().filter { !$0.contains("pam_faceunlock.so") })
    }

    private static func existingLines() -> [String] {
        let source = FileManager.default.fileExists(atPath: sudoLocal) ? sudoLocal : template
        let text = (try? String(contentsOfFile: source, encoding: .utf8)) ?? ""
        return text.components(separatedBy: "\n")
    }

    private static func backup() throws {
        guard FileManager.default.fileExists(atPath: sudoLocal) else { return }
        let dest = "\(sudoLocal).bak.\(Int(Date().timeIntervalSince1970))"
        try FileManager.default.copyItem(atPath: sudoLocal, toPath: dest)
    }

    private static func write(_ lines: [String]) throws {
        let tmp = sudoLocal + ".new"
        try lines.joined(separator: "\n").write(toFile: tmp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o444, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: tmp)
        if FileManager.default.fileExists(atPath: sudoLocal) {
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: sudoLocal), withItemAt: URL(fileURLWithPath: tmp))
        } else {
            try FileManager.default.moveItem(atPath: tmp, toPath: sudoLocal)
        }
    }

    public enum Failure: Error, CustomStringConvertible {
        case moduleMissing
        public var description: String { "The PAM module isn't installed at \(modulePath). Run Support/install.sh first." }
    }
}
