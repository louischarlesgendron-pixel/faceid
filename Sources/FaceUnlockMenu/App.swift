import AppKit
import SwiftUI

/// Menu bar companion. It does not touch face data itself: anything that
/// changes enrolled faces runs `sudo faceunlock …` in Terminal, so the
/// admin password (or Touch ID) is always required to add a face.
@main
struct FaceUnlockMenuApp: App {
    @StateObject private var status = Status()

    var body: some Scene {
        MenuBarExtra("Face Unlock", systemImage: status.enabledForSudo ? "faceid" : "person.crop.circle.badge.questionmark") {
            Text(status.enabledForSudo ? "Face unlock is on for sudo" : "Face unlock is off for sudo")
            Divider()
            Button("Add a face…") { runInTerminal("sudo /usr/local/libexec/faceunlock enroll") }
            Button("Test recognition…") { runInTerminal("sudo /usr/local/libexec/faceunlock test") }
            Button("List faces…") { runInTerminal("sudo /usr/local/libexec/faceunlock list") }
            Button("Remove all faces…") { runInTerminal("sudo /usr/local/libexec/faceunlock remove all") }
            Divider()
            Button("Refresh") { status.refresh() }
            Button("Quit") { NSApp.terminate(nil) }
        }
    }

    private func runInTerminal(_ command: String) {
        let script = "tell application \"Terminal\" to activate\ntell application \"Terminal\" to do script \"\(command)\""
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
    }
}

@MainActor
final class Status: ObservableObject {
    @Published var enabledForSudo = false
    init() { refresh() }

    func refresh() {
        let text = (try? String(contentsOfFile: "/etc/pam.d/sudo_local", encoding: .utf8)) ?? ""
        enabledForSudo = text.split(separator: "\n").contains { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            return !l.hasPrefix("#") && l.contains("pam_faceunlock.so")
        }
    }
}
