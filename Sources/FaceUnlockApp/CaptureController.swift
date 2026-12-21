import AVFoundation
import FaceUnlockCore
import Foundation

/// Drives the camera for the enrollment and test sheets and publishes UI state.
/// Frame work happens on the camera queue; published state is updated on the main actor.
@MainActor
final class CaptureController: ObservableObject {
    enum Mode { case enroll, test }
    enum Hint: Equatable {
        case starting, lookAtCamera, moveCloser, oneFace, keepMoving, blink, holdStill, done
        case cameraDenied, failed(String)

        var text: String {
            switch self {
            case .starting: return "Starting camera…"
            case .lookAtCamera: return "Position your face in the circle."
            case .moveCloser: return "Move a little closer."
            case .oneFace: return "Make sure only your face is visible."
            case .keepMoving: return "Move your head slowly to complete the circle."
            case .blink: return "Look at the camera and blink."
            case .holdStill: return "Hold still…"
            case .done: return ""
            case .cameraDenied: return "Face Unlock needs camera access. Turn it on in System Settings › Privacy & Security › Camera."
            case .failed(let m): return m
            }
        }
    }

    nonisolated static let segmentCount = 48

    @Published private(set) var segments = [Bool](repeating: false, count: segmentCount)
    @Published private(set) var hint: Hint = .starting
    @Published private(set) var faceVisible = false
    @Published private(set) var finished = false

    let camera = Camera()
    var session: AVCaptureSession { camera.session }
    let mode: Mode
    private(set) var embedderID = ""

    // Touched only on the camera queue.
    private var worker: Worker?

    init(mode: Mode) { self.mode = mode }

    var progress: Double { Double(segments.filter { $0 }.count) / Double(Self.segmentCount) }

    func start(devFallback: Bool) async {
        guard await Camera.requestAccess() else { hint = .cameraDenied; return }
        let embedder: FaceEmbedder
        do { embedder = try Embedders.best(allowDevFallback: devFallback) }
        catch { hint = .failed("No face recognition model is installed."); return }
        embedderID = embedder.identifier
        let worker = Worker(mode: mode, embedder: embedder) { [weak self] update in
            Task { @MainActor in self?.apply(update) }
        }
        self.worker = worker
        do {
            try camera.start { buffer in worker.process(buffer) }
            hint = mode == .enroll ? .lookAtCamera : .blink
        } catch {
            hint = .failed(String(describing: error))
        }
    }

    func stop() { camera.stop() }

    /// Embeddings captured so far, plus whether a blink was seen.
    func result() -> (embeddings: [[Float]], blinked: Bool) { worker?.snapshot() ?? ([], false) }

    private func apply(_ u: Worker.Update) {
        faceVisible = u.faceVisible
        for i in u.newSegments where i < segments.count { segments[i] = true }
        if u.complete && !finished {
            finished = true
            segments = segments.map { _ in true }
            hint = .done
            camera.stop()
        } else if !finished {
            hint = u.hint
        }
    }
}

/// Camera-queue side. Not main-actor isolated.
private final class Worker: @unchecked Sendable {
    struct Update {
        var faceVisible: Bool
        var hint: CaptureController.Hint
        var newSegments: [Int] = []
        var complete = false
    }

    private let mode: CaptureController.Mode
    private let embedder: FaceEmbedder
    private let analyzer = FaceAnalyzer()
    private let send: (Update) -> Void
    private let lock = NSLock()

    private var embeddings: [[Float]] = []
    private var filled = Set<Int>()
    private var blink = BlinkDetector()
    private var lastCapture = Date.distantPast
    private var centreCaptures = 0
    private var startedAt = Date()
    private var done = false

    init(mode: CaptureController.Mode, embedder: FaceEmbedder, send: @escaping (Update) -> Void) {
        self.mode = mode; self.embedder = embedder; self.send = send
    }

    func snapshot() -> ([[Float]], Bool) {
        lock.lock(); defer { lock.unlock() }
        return (embeddings, blink.blinked)
    }

    func process(_ buffer: CVPixelBuffer) {
        lock.lock(); let isDone = done; lock.unlock()
        if isDone { return }

        switch analyzer.analyze(buffer) {
        case .noFace: send(Update(faceVisible: false, hint: .lookAtCamera))
        case .multipleFaces: send(Update(faceVisible: false, hint: .oneFace))
        case .face(let face) where face.aligned:
            if face.relativeSize < 0.18 { send(Update(faceVisible: true, hint: .moveCloser)); return }
            mode == .enroll ? enroll(face) : test(face)
        case .face:
            send(Update(faceVisible: true, hint: .lookAtCamera))
        }
    }

    private func enroll(_ face: FaceObservation) {
        var update = Update(faceVisible: true, hint: .keepMoving)
        let now = Date()
        var capture = false

        if let o = face.headOffset {
            // Mirror x so the ring fills on the side the user turns towards in the mirrored preview.
            let dx = -Double(o.x), dy = Double(o.y)
            let magnitude = (dx * dx + dy * dy).squareRoot()
            if magnitude > 0.035 {
                var angle = atan2(dy, dx)                    // -π...π, 0 = right
                if angle < 0 { angle += 2 * .pi }
                let n = CaptureController.segmentCount
                let centre = Int((angle / (2 * .pi)) * Double(n)) % n
                let fresh = (-2...2).map { (centre + $0 + n) % n }.filter { !filled.contains($0) }
                if !fresh.isEmpty {
                    filled.formUnion(fresh)
                    update.newSegments = fresh
                    capture = true
                }
            } else if centreCaptures < 5 {
                capture = true
                centreCaptures += 1
            }
        }
        // Fallback so enrollment always finishes even if head direction can't be read.
        if face.headOffset == nil && now.timeIntervalSince(lastCapture) > 0.3 { capture = true }

        if capture && now.timeIntervalSince(lastCapture) > 0.12, let e = try? embedder.embed(face.crop) {
            lock.lock()
            embeddings.append(e)
            lastCapture = now
            lock.unlock()
        }

        lock.lock()
        let count = embeddings.count
        let coverage = Double(filled.count) / Double(CaptureController.segmentCount)
        let complete = (coverage >= 0.85 && count >= 10) || count >= 30
        if complete { done = true }
        lock.unlock()

        if face.headOffset == nil {
            let n = CaptureController.segmentCount
            update.newSegments = (0..<min(n, count * n / 30)).map { $0 }
        }
        update.complete = complete
        send(update)
    }

    private func test(_ face: FaceObservation) {
        lock.lock()
        blink.feed(face.eyeOpenness)
        let blinked = blink.blinked
        lock.unlock()

        if let e = try? embedder.embed(face.crop) {
            lock.lock(); embeddings.append(e); lock.unlock()
        }
        lock.lock()
        let count = embeddings.count
        let timedOut = Date().timeIntervalSince(startedAt) > 6
        let complete = (blinked && count >= 5) || (timedOut && count >= 3)
        if complete { done = true }
        // Fill the ring as a simple progress indicator.
        let n = CaptureController.segmentCount
        let shown = min(n, count * n / 12)
        lock.unlock()
        send(Update(faceVisible: true, hint: blinked ? .holdStill : .blink, newSegments: Array(0..<shown), complete: complete))
    }
}
