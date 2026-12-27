import CoreFoundation
import Darwin
import Foundation

/// Asks you to approve a sudo command after a face match.
///
/// Your face only shows that you're at the Mac, not that you asked for this command: a program
/// in the background can run sudo too. The dialog is drawn by macOS outside the asking program,
/// which can't press its buttons without Accessibility permission.
public enum SudoApproval {
    /// pam_faceunlock waits a little longer than this (APPROVAL_SECONDS).
    public static let timeout: TimeInterval = 15

    public struct Request: Sendable {
        public var command: String
        public var askedBy: String
        public init(command: String, askedBy: String) { self.command = command; self.askedBy = askedBy }
    }

    /// The sudo command that started this helper, and the program that ran it.
    public static func requester() -> Request {
        let sudo = getppid()
        let args = arguments(of: sudo)
        var names: [String] = []
        var pid = parent(of: sudo)
        while let p = pid, p > 1, names.count < 8 {
            if let path = path(of: p) { names.append(path) }
            pid = parent(of: p)
        }
        // The app at the top (Terminal, for example) says more than the shell in between.
        let app = names.last { $0.contains(".app/") }
        let shown = [names.first, app == names.first ? nil : app].compactMap { $0 }.joined(separator: ", in ")
        return Request(command: args.isEmpty ? "unknown" : args.joined(separator: " "),
                       askedBy: shown.isEmpty ? "unknown" : shown)
    }

    /// True only if you clicked Approve. Timing out or "Use Password" falls through to
    /// Touch ID and your password.
    public static func ask(_ request: Request, timeout: TimeInterval = SudoApproval.timeout) -> Bool {
        var response: CFOptionFlags = 0
        // The safe choice is the default button, so a stray Return doesn't approve.
        let error = CFUserNotificationDisplayAlert(
            timeout, kCFUserNotificationCautionAlertLevel, nil, nil, nil,
            "Allow this command to run as administrator?" as CFString,
            "\(clean(request.command, 300))\n\nAsked by \(clean(request.askedBy, 300))\n\nFace Unlock recognized you. Only approve this if you just ran it." as CFString,
            "Use Password" as CFString, "Approve" as CFString, nil, &response)
        return error == 0 && response & 3 == kCFUserNotificationAlternateResponse
    }

    /// One line, no control or invisible characters, limited length: the asking program picks this text.
    static func clean(_ s: String, _ limit: Int) -> String {
        let scalars = s.unicodeScalars.map { u -> Character in
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return " "
            default: return Character(u)
            }
        }
        return scalars.count > limit ? String(scalars.prefix(limit)) + "… (shortened)" : String(scalars)
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        // Layout: argc, executable path, zero padding, then argc zero-terminated strings.
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size && buffer[i] != 0 { i += 1 }
        while i < size && buffer[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < argc && i < size {
            let start = i
            while i < size && buffer[i] != 0 { i += 1 }
            out.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return out
    }
}
