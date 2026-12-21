import CoreVideo
import Foundation

public enum VerifyOutcome: Equatable {
    case match(score: Float)
    case noMatch(bestScore: Float)
    case timedOut
    case noTemplates
    case error(String)

    /// Exit code contract with pam_faceunlock: 0 = authenticated, anything else = not.
    public var exitCode: Int32 {
        if case .match = self { return 0 }
        if case .noMatch = self { return 1 }
        return 2
    }
}

/// Runs camera + analysis until a decision or the deadline. Blocking; call off the main thread.
public final class FaceVerifier {
    private let config: FaceUnlockConfig
    private let embedder: FaceEmbedder
    private let templates: [FaceTemplate]

    public init(config: FaceUnlockConfig, embedder: FaceEmbedder, templates: [FaceTemplate]) {
        self.config = config; self.embedder = embedder; self.templates = templates
    }

    public func run() -> VerifyOutcome {
        guard templates.contains(where: { $0.embedder == embedder.identifier }) else { return .noTemplates }

        let camera = Camera()
        let analyzer = FaceAnalyzer()
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()        // guards `outcome`
        let state = NSLock()       // guards streak / bestScore / blink
        var outcome: VerifyOutcome?
        var streak = 0
        var bestScore: Float = -1
        var blink = BlinkDetector()

        func finish(_ o: VerifyOutcome) {
            lock.lock(); defer { lock.unlock() }
            guard outcome == nil else { return }
            outcome = o; done.signal()
        }

        do {
            try camera.start { [config, embedder, templates] buffer in
                guard case .face(let face) = analyzer.analyze(buffer), face.aligned else {
                    state.lock(); streak = 0; state.unlock(); return
                }
                guard let probe = try? embedder.embed(face.crop) else { return }
                let score = Similarity.best(probe, against: templates, embedder: embedder.identifier)
                state.lock()
                blink.feed(face.eyeOpenness)
                bestScore = max(bestScore, score)
                streak = score >= config.matchThreshold ? streak + 1 : 0
                let decided = streak >= config.requiredMatchingFrames && (!config.requireBlink || blink.blinked)
                state.unlock()
                if decided { finish(.match(score: score)) }
            }
        } catch {
            return .error(String(describing: error))
        }

        let timedOut = done.wait(timeout: .now() + config.timeout) == .timedOut
        camera.stop()
        if timedOut {
            state.lock(); let best = bestScore; state.unlock()
            // A good score without a blink is still a refusal.
            finish(best >= config.matchThreshold ? .timedOut : .noMatch(bestScore: best))
        }
        lock.lock(); defer { lock.unlock() }
        return outcome ?? .timedOut
    }
}

public enum EnrollProgress {
    case needFace, multipleFaces, captured(Int, of: Int)
}

/// Captures N good frames of a single face and returns a template.
public final class FaceEnroller {
    private let config: FaceUnlockConfig
    private let embedder: FaceEmbedder

    public init(config: FaceUnlockConfig, embedder: FaceEmbedder) {
        self.config = config; self.embedder = embedder
    }

    public func run(label: String, timeout: TimeInterval = 30,
                    progress: @escaping (EnrollProgress) -> Void) throws -> FaceTemplate {
        let camera = Camera()
        let analyzer = FaceAnalyzer()
        let done = DispatchSemaphore(value: 0)
        var embeddings: [[Float]] = []
        var lastCapture = Date.distantPast
        let target = config.enrollmentFrames

        try camera.start { [embedder] buffer in
            guard embeddings.count < target else { return }
            switch analyzer.analyze(buffer) {
            case .noFace: progress(.needFace)
            case .multipleFaces: progress(.multipleFaces)
            case .face(let face) where !face.aligned:
                progress(.needFace)
            case .face(let face):
                // Space captures out so the user can turn their head slightly between them.
                guard Date().timeIntervalSince(lastCapture) > 0.25,
                      let e = try? embedder.embed(face.crop) else { return }
                lastCapture = Date()
                embeddings.append(e)
                progress(.captured(embeddings.count, of: target))
                if embeddings.count == target { done.signal() }
            }
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        camera.stop()
        guard !timedOut else { throw EnrollError.timedOut(captured: embeddings.count) }
        return FaceTemplate(label: label, embedder: embedder.identifier, embeddings: embeddings)
    }

    public enum EnrollError: Error, CustomStringConvertible {
        case timedOut(captured: Int)
        public var description: String {
            switch self { case .timedOut(let n): return "Timed out after capturing \(n) frames. Check lighting and face the camera." }
        }
    }
}
