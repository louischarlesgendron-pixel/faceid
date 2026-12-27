import CoreML
import CryptoKit
import FaceUnlockCore
import Foundation

// faceunlock — enroll and verify faces.
//
//   sudo faceunlock enroll [--label NAME]      add a face for the user who ran sudo
//   sudo faceunlock list                       list enrolled faces
//   sudo faceunlock remove <id|all>            remove faces
//   sudo faceunlock install-model <file.mlmodel|.mlpackage>
//   sudo faceunlock test                       run a verification and print the score
//   faceunlock verify --user NAME              used by pam_faceunlock (exit 0 = match)
//
// Used by the Face Unlock app through the macOS administrator prompt:
//   faceunlock import <payload.json> --sha256 HEX --user NAME    save a face the app captured
//   faceunlock score <probe.json> --sha256 HEX --user NAME       score a probe the app captured (prints JSON)
//   faceunlock enable-sudo | disable-sudo
//   faceunlock set strictness relaxed|standard|strict
//   faceunlock set blink on|off

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("faceunlock: \(message)\n".utf8))
    exit(code)
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func requireRoot() {
    if getuid() != 0 { fail("this command changes root-owned face data; run it with sudo") }
}

/// The human behind sudo, not root.
func targetUser() -> String {
    let sudoUser = ProcessInfo.processInfo.environment["SUDO_USER"].flatMap { $0.isEmpty ? nil : $0 }
    let user = option("--user") ?? sudoUser ?? NSUserName()
    // Used in a file path.
    guard TemplateStore.isValidUser(user) else { fail("not a valid user name") }
    return user
}

/// Reads a file the app handed over, once, and refuses it unless it's what you approved.
func readPayload(_ url: URL) throws -> Data {
    guard let expected = option("--sha256") else { fail("--sha256 is required") }
    let data = try Data(contentsOf: url)
    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard actual == expected.lowercased() else { fail("the file changed after you approved it; nothing was saved") }
    return data
}

func ensureCamera() {
    let sema = DispatchSemaphore(value: 0)
    var granted = false
    // Detached: top-level code runs on the main actor, which sema.wait() blocks.
    Task.detached { granted = await Camera.requestAccess(); sema.signal() }
    sema.wait()
    if !granted { fail(String(describing: CameraError.notAuthorized)) }
}

let devFallback = ProcessInfo.processInfo.environment["FACEUNLOCK_ALLOW_DEV_EMBEDDER"] == "1"
let config = FaceUnlockConfig.load()

switch command {
case "enroll":
    requireRoot()
    ensureCamera()
    let user = targetUser()
    let label = option("--label") ?? "Face \(Date().formatted(date: .abbreviated, time: .shortened))"
    do {
        let embedder = try Embedders.best(allowDevFallback: devFallback)
        print("Look at the camera and turn your head slightly left and right…")
        let template = try FaceEnroller(config: config, embedder: embedder).run(label: label) { p in
            switch p {
            case .needFace: break
            case .multipleFaces: print("\rOnly one face should be visible.", terminator: "")
            case .captured(let n, let total): print("\rCaptured \(n)/\(total)", terminator: "")
            }
            fflush(stdout)
        }
        let store = TemplateStore(user: user)
        try store.save(try store.load() + [template])
        print("\nEnrolled \"\(label)\" for \(user) (id \(template.id)).")
    } catch { fail(String(describing: error)) }

case "list":
    requireRoot()
    do {
        let templates = try TemplateStore(user: targetUser()).load()
        if templates.isEmpty { print("No faces enrolled.") }
        for t in templates { print("\(t.id)  \(t.label)  \(t.embedder)  \(t.embeddings.count) frames") }
    } catch { fail(String(describing: error)) }

case "remove":
    requireRoot()
    guard args.count >= 2 else { fail("usage: sudo faceunlock remove <id|all>") }
    let store = TemplateStore(user: targetUser())
    do {
        let kept = args[1] == "all" ? [] : try store.load().filter { $0.id.uuidString != args[1] }
        try store.save(kept)
        print("Done. \(kept.count) face(s) remain.")
    } catch { fail(String(describing: error)) }

case "install-model":
    requireRoot()
    guard args.count >= 2 else { fail("usage: sudo faceunlock install-model <file.mlmodel|.mlpackage>") }
    do {
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: args[1]))
        let dest = CoreMLFaceEmbedder.defaultModelURL
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.createDirectory(at: FaceUnlockConfig.storeDirectory, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: compiled, to: dest)
        // The model is not secret; the app needs to read it to make embeddings.
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["-R", "a+rX", dest.path]
        try chmod.run(); chmod.waitUntilExit()
        // Reset the threshold to this model's "standard" value: cosine scales differ between models.
        var cfg = config
        cfg.matchThreshold = ModelProfile.installed().standard
        try cfg.save()
        print("Installed model at \(dest.path) (standard threshold \(cfg.matchThreshold)). Re-enroll your faces: templates from another model are ignored.")
    } catch { fail(String(describing: error)) }

case "verify", "test":
    let isTest = command == "test"
    if isTest { requireRoot(); ensureCamera() }
    do {
        let templates = try TemplateStore(user: targetUser()).load()
        // The PAM path never uses the dev embedder, even if the env var is set.
        let embedder = try Embedders.best(allowDevFallback: isTest && devFallback)
        let watchdog = DispatchWorkItem { exit(2) }
        if !isTest {
            // A hung camera must not hold up sudo while pam_faceunlock waits for the approval below.
            DispatchQueue.global().asyncAfter(deadline: .now() + config.timeout + 1, execute: watchdog)
        }
        let outcome = FaceVerifier(config: config, embedder: embedder, templates: templates).run()
        watchdog.cancel()
        if !isTest, case .match = outcome {
            // Being in front of the camera isn't consent: any program can run sudo.
            guard SudoApproval.ask(SudoApproval.requester()) else { exit(1) }
        }
        if isTest { print(outcome) }
        exit(outcome.exitCode)
    } catch {
        fail(String(describing: error))
    }

case "import":
    requireRoot()
    guard args.count >= 2 else { fail("usage: faceunlock import <payload.json> --user NAME") }
    do {
        let url = URL(fileURLWithPath: args[1])
        let payload = try JSONDecoder().decode(EnrollmentPayload.self, from: readPayload(url))
        // Only accept embeddings from the model that is installed, so a payload made
        // with the insecure dev embedder can never become a real template.
        let embedder = try Embedders.best(allowDevFallback: false)
        guard payload.embedder == embedder.identifier else { fail("payload was made with \(payload.embedder), installed model is \(embedder.identifier)") }
        guard (5...100).contains(payload.embeddings.count),
              let dim = payload.embeddings.first?.count, dim > 0,
              payload.embeddings.allSatisfy({ $0.count == dim && $0.allSatisfy(\.isFinite) }) else { fail("payload is malformed") }
        let label = String(payload.label.prefix(64))
        let store = TemplateStore(user: targetUser())
        let template = FaceTemplate(label: label.isEmpty ? "Face" : label, embedder: payload.embedder, embeddings: payload.embeddings)
        try store.save(try store.load() + [template])
        try? FileManager.default.removeItem(at: url)
        print(template.id.uuidString)
    } catch { fail(String(describing: error)) }

case "score":
    requireRoot()
    guard args.count >= 2 else { fail("usage: faceunlock score <probe.json> --user NAME") }
    do {
        let url = URL(fileURLWithPath: args[1])
        let probe = try JSONDecoder().decode(ProbePayload.self, from: readPayload(url))
        try? FileManager.default.removeItem(at: url)
        let templates = try TemplateStore(user: targetUser()).load()
        let best = probe.embeddings.map { Similarity.best($0, against: templates, embedder: probe.embedder) }.max() ?? -1
        let result = ScoreResult(bestScore: best, threshold: config.matchThreshold,
                                 blinkRequired: config.requireBlink, blinked: probe.blinked)
        print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
    } catch { fail(String(describing: error)) }

case "grant-read":
    // Re-save so the user-read ACL is applied to templates made before it existed.
    requireRoot()
    do {
        let store = TemplateStore(user: targetUser())
        try store.save(try store.load())
        print("Done.")
    } catch { fail(String(describing: error)) }

case "enable-sudo":
    requireRoot()
    do { try SudoIntegration.enable(); print("Face Unlock is on for sudo.") } catch { fail(String(describing: error)) }

case "disable-sudo":
    requireRoot()
    do { try SudoIntegration.disable(); print("Face Unlock is off for sudo.") } catch { fail(String(describing: error)) }

case "set":
    requireRoot()
    guard args.count >= 3 else { fail("usage: faceunlock set strictness|blink VALUE") }
    var cfg = config
    switch (args[1], args[2]) {
    case ("strictness", let v):
        guard let s = FaceUnlockConfig.Strictness(rawValue: v) else { fail("strictness must be relaxed, standard or strict") }
        cfg.matchThreshold = ModelProfile.installed().threshold(s)
    case ("blink", "on"): cfg.requireBlink = true
    case ("blink", "off"): cfg.requireBlink = false
    default: fail("unknown setting")
    }
    do { try cfg.save(); print("Saved.") } catch { fail(String(describing: error)) }

default:
    print("""
    usage:
      sudo faceunlock enroll [--label NAME]
      sudo faceunlock list
      sudo faceunlock remove <id|all>
      sudo faceunlock install-model <file.mlmodel|.mlpackage>
      sudo faceunlock test
    """)
}
