import AppKit
import AVFoundation
import CryptoKit
import FaceUnlockCore
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var faces: [FaceSummary] = []
    @Published var sudoEnabled = false
    @Published var touchIDForSudo = false
    @Published var helperInstalled = false
    @Published var moduleInstalled = false
    @Published var modelInstalled = false
    @Published var strictness: FaceUnlockConfig.Strictness = .standard
    @Published var requireBlink = true
    @Published var lockUnlockEnabled = false
    @Published var lockUnlockPaused: String?
    @Published var lockStartMode: LockSettings.StartMode = .onWake
    @Published var lockBadgeStyle: LockSettings.BadgeStyle = .notch
    /// The lock-screen helper shares the app's permissions; it can't ask for them while locked.
    @Published var lockUnlockMissingPermission: String?
    @Published var busy = false
    @Published var errorMessage: String?

    let user = NSUserName()
    let devEmbedderAllowed = ProcessInfo.processInfo.environment["FACEUNLOCK_ALLOW_DEV_EMBEDDER"] == "1"

    init() {
        // A saved password that nothing uses, for example after an interrupted setup.
        if !LockAgentInstaller.isInstalled { LockKeychain.delete(user: user) }
        refresh()
    }

    /// With FACEUNLOCK_ALLOW_DEV_EMBEDDER=1 the setup flow opens without the helper or a model,
    /// so the UI can be tried during development. Saving still needs the helper.
    var canEnroll: Bool { (helperInstalled && modelInstalled) || devEmbedderAllowed }

    func refresh() {
        faces = TemplateStore(user: user).loadIndex().sorted { $0.createdAt < $1.createdAt }
        sudoEnabled = SudoIntegration.isEnabled
        touchIDForSudo = SudoIntegration.touchIDEnabled
        helperInstalled = Privileged.helperInstalled
        moduleInstalled = SudoIntegration.moduleInstalled
        modelInstalled = FileManager.default.fileExists(atPath: CoreMLFaceEmbedder.defaultModelURL.path)
        lockUnlockEnabled = LockAgentInstaller.isInstalled
        lockUnlockPaused = LockSettings.pausedReason
        lockStartMode = LockSettings.startMode
        lockBadgeStyle = LockSettings.badgeStyle
        let cameraOK = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        lockUnlockMissingPermission = !lockUnlockEnabled ? nil
            : !cameraOK ? "Camera"
            : !AccessibilityPermission.isGranted ? "Accessibility" : nil
        let cfg = FaceUnlockConfig.load()
        strictness = ModelProfile.installed().nearest(to: cfg.matchThreshold)
        requireBlink = cfg.requireBlink
    }

    // MARK: Actions (each one goes through the administrator prompt)

    func setSudo(_ on: Bool) {
        perform(on ? ["enable-sudo"] : ["disable-sudo"],
                prompt: on ? "Face Unlock wants to let your face approve sudo." : "Face Unlock wants to stop using your face for sudo.")
    }

    // MARK: Lock screen (experimental)

    /// Lets the helper (running as you) read your face templates, then starts it.
    func enableLockUnlock() async throws {
        _ = try await Privileged.run(["grant-read", "--user", user],
                                     prompt: "Face Unlock wants to let its lock-screen helper read your saved face.")
        try LockAgentInstaller.install()
        LockSettings.pausedReason = nil
        refresh()
    }

    func setLockBadgeStyle(_ style: LockSettings.BadgeStyle) {
        LockSettings.badgeStyle = style
        lockBadgeStyle = style
    }

    func setLockStartMode(_ mode: LockSettings.StartMode) {
        LockSettings.startMode = mode
        lockStartMode = mode
    }

    func disableLockUnlock() {
        LockAgentInstaller.remove()
        LockKeychain.delete(user: user)
        LockSettings.pausedReason = nil
        refresh()
    }

    func setStrictness(_ s: FaceUnlockConfig.Strictness) {
        guard s != strictness else { return }
        perform(["set", "strictness", s.rawValue], prompt: "Face Unlock wants to change how strictly it matches your face.")
    }

    func setRequireBlink(_ on: Bool) {
        guard on != requireBlink else { return }
        perform(["set", "blink", on ? "on" : "off"], prompt: "Face Unlock wants to change its liveness setting.")
    }

    func remove(_ face: FaceSummary) {
        perform(["remove", face.id.uuidString, "--user", user], prompt: "Face Unlock wants to remove “\(face.label)”.")
    }

    func save(_ payload: EnrollmentPayload) async throws {
        let (url, sha) = try writeTemp(payload, name: "enroll")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await Privileged.run(["import", url.path, "--sha256", sha, "--user", user], prompt: "Face Unlock wants to save your face.")
        refresh()
    }

    func score(_ probe: ProbePayload) async throws -> ScoreResult {
        let (url, sha) = try writeTemp(probe, name: "probe")
        defer { try? FileManager.default.removeItem(at: url) }
        let out = try await Privileged.run(["score", url.path, "--sha256", sha, "--user", user], prompt: "Face Unlock wants to compare your face with the saved ones.")
        return try JSONDecoder().decode(ScoreResult.self, from: Data(out.utf8))
    }

    func installModel() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Face Recognition Model"
        panel.message = "Choose a Core ML face-embedding model (.mlpackage or .mlmodel)."
        panel.allowedContentTypes = [UTType(filenameExtension: "mlpackage"), UTType(filenameExtension: "mlmodel")].compactMap { $0 }
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform(["install-model", url.path], prompt: "Face Unlock wants to install a face recognition model.")
    }

    func openSecurityNotes() {
        NSWorkspace.shared.open(URL(string: "https://github.com/louischarlesgendron-pixel/faceid/blob/main/SECURITY.md")!)
    }

    private func perform(_ args: [String], prompt: String) {
        busy = true
        Task {
            defer { busy = false; refresh() }
            do { _ = try await Privileged.run(args, prompt: prompt) }
            catch let e as Privileged.Failure where e.isUserCancel { }
            catch { errorMessage = error.localizedDescription }
        }
    }

    /// Also returns the data's SHA-256. It goes in the command you approve, so another program
    /// can't swap the file while the administrator prompt is open.
    private func writeTemp<T: Encodable>(_ value: T, name: String) throws -> (URL, String) {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("faceunlock-\(name)-\(UUID().uuidString).json")
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return (url, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
}
