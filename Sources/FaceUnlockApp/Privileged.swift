import Foundation

/// Runs the root-owned helper through the standard macOS administrator prompt
/// (which also accepts Touch ID where the system allows it). The app itself never
/// runs as root and never writes face data directly.
enum Privileged {
    static let helper = "/usr/local/libexec/faceunlock"

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        var isUserCancel: Bool { message.contains("-128") || message.localizedCaseInsensitiveContains("canceled") }
    }

    static var helperInstalled: Bool { FileManager.default.isExecutableFile(atPath: helper) }

    /// Returns the helper's stdout.
    static func run(_ arguments: [String], prompt: String) async throws -> String {
        guard helperInstalled else {
            throw Failure(message: "The Face Unlock helper isn’t installed. Run “sudo ./Support/install.sh” from the project folder.")
        }
        let command = ([helper] + arguments).map(shellQuote).joined(separator: " ")
        let source = "do shell script \(appleScriptString(command)) with prompt \(appleScriptString(prompt)) with administrator privileges"
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let error {
                    let msg = (error[NSAppleScript.errorMessage] as? String) ?? "Unknown error"
                    let num = (error[NSAppleScript.errorNumber] as? Int).map { " (\($0))" } ?? ""
                    cont.resume(throwing: Failure(message: msg + num))
                } else {
                    cont.resume(returning: result?.stringValue ?? "")
                }
            }
        }
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
