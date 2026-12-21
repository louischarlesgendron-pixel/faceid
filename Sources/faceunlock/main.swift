import CoreML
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
    if let u = option("--user") { return u }
    if let u = ProcessInfo.processInfo.environment["SUDO_USER"], !u.isEmpty { return u }
    return NSUserName()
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
        print("Installed model at \(dest.path). Re-enroll your faces: templates from another model are ignored.")
    } catch { fail(String(describing: error)) }

case "verify", "test":
    let isTest = command == "test"
    if isTest { requireRoot(); ensureCamera() }
    do {
        let templates = try TemplateStore(user: targetUser()).load()
        // The PAM path never uses the dev embedder, even if the env var is set.
        let embedder = try Embedders.best(allowDevFallback: isTest && devFallback)
        let outcome = FaceVerifier(config: config, embedder: embedder, templates: templates).run()
        if isTest { print(outcome) }
        exit(outcome.exitCode)
    } catch {
        fail(String(describing: error))
    }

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
