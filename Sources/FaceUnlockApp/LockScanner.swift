import AVFoundation
import CoreML
import FaceUnlockCore
import Foundation
import os

/// Long-lived camera + model for the lock-screen helper, so a scan starts in well under a second.
///
/// The Core ML model and Vision are loaded once and warmed up with one inference. The capture
/// session is configured once with the built-in camera; each scan only calls startRunning, and
/// stopRunning when it ends, so the camera (and its green light) is off between scans.
final class LockScanner: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Outcome: CustomStringConvertible {
        case match(score: Float)
        case noMatch(bestScore: Float, blinked: Bool)
        case cancelled(String)
        case failed(String)

        var description: String {
            switch self {
            case .match(let s): return "match \(s)"
            case .noMatch(let s, let b): return "no match in time (best score \(s), blink \(b ? "seen" : "not seen"))"
            case .cancelled(let why): return "cancelled: \(why)"
            case .failed(let why): return "failed: \(why)"
            }
        }
    }

    /// Seconds from the trigger to each stage of the last scan, for the log.
    struct Timings: CustomStringConvertible {
        var running: Double?
        var firstFrame: Double?
        var firstFace: Double?
        var decided: Double?
        var description: String {
            func f(_ v: Double?) -> String { v.map { String(format: "%.2fs", $0) } ?? "-" }
            return "camera running \(f(running)), first frame \(f(firstFrame)), first face \(f(firstFace)), decided \(f(decided))"
        }
    }

    private let log = Logger(subsystem: "dev.faceid.FaceUnlock", category: "lockagent")
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "faceunlock.lockscanner.session", qos: .userInteractive)
    private let frameQueue = DispatchQueue(label: "faceunlock.lockscanner.frames", qos: .userInteractive)
    private let analyzer = FaceAnalyzer()
    private var embedder: CoreMLFaceEmbedder?
    private var configured = false

    // Per-scan state, guarded by `lock`.
    private let lock = NSLock()
    private var active = false
    private var started = Date()
    private var templates: [FaceTemplate] = []
    private var threshold: Float = 1
    private var requiredFrames = 2
    private var requireBlink = true
    private var streak = 0
    private var bestScore: Float = -1
    private var blink = BlinkDetector()
    private var outcome: Outcome?
    private var timings = Timings()
    private var shouldContinue: () -> String? = { nil }
    private var done = DispatchSemaphore(value: 0)

    /// Loads and warms up the model, and configures the camera if access is already granted.
    func prepare() {
        let t = Date()
        do {
            let e = try CoreMLFaceEmbedder()
            // One inference now, so the first real frame doesn't pay for model compilation.
            if let blank = Self.blankImage() { _ = try? e.embed(blank) }
            embedder = e
            log.notice("model loaded and warmed up in \(String(format: "%.2f", Date().timeIntervalSince(t)), privacy: .public)s")
        } catch {
            log.error("can't load the face model: \(String(describing: error), privacy: .public)")
        }
        sessionQueue.async { [weak self] in self?.configureIfNeeded() }
    }

    private func configureIfNeeded() {
        guard !configured, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        let t = Date()
        // The built-in camera directly: no discovery session on the hot path.
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            log.error("no camera found")
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            log.error("can't attach the camera")
            return
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        configured = true
        log.notice("camera configured (\(device.localizedName, privacy: .public)) in \(String(format: "%.2f", Date().timeIntervalSince(t)), privacy: .public)s")
    }

    /// Runs one scan and blocks until a decision, `timeout`, or `shouldContinue` returns a reason to stop.
    /// With `requireBlink`, a blink seen at any point counts; `requiredFrames` consecutive matching frames are needed.
    func scan(user: String, threshold: Float, requiredFrames: Int, requireBlink: Bool, timeout: TimeInterval,
              triggeredAt: Date, shouldContinue: @escaping () -> String?) -> (Outcome, Timings) {
        guard let embedder else { return (.failed("no face model"), Timings()) }
        let templates: [FaceTemplate]
        do { templates = try TemplateStore(user: user).load().filter { $0.embedder == embedder.identifier } }
        catch { return (.failed("can't read your saved face: \(error)"), Timings()) }
        guard !templates.isEmpty else { return (.failed("no face saved for this model"), Timings()) }

        lock.lock()
        self.templates = templates
        self.threshold = threshold
        self.requiredFrames = requiredFrames
        self.requireBlink = requireBlink
        self.shouldContinue = shouldContinue
        started = triggeredAt
        streak = 0; bestScore = -1; blink = BlinkDetector(); outcome = nil; timings = Timings()
        done = DispatchSemaphore(value: 0)
        active = true
        let done = self.done
        lock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureIfNeeded()
            guard self.configured else { self.finish(.failed("camera not available")); return }
            if !self.session.isRunning { self.session.startRunning() }
            self.lock.lock()
            if self.active { self.timings.running = Date().timeIntervalSince(self.started) }
            self.lock.unlock()
        }

        // Wait in short slices so an unlock or other stop reason ends the scan quickly.
        let deadline = Date().addingTimeInterval(timeout)
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if let why = shouldContinue() { finish(.cancelled(why)); break }
            if Date() > deadline {
                lock.lock(); let best = bestScore, blinked = blink.blinked; lock.unlock()
                finish(.noMatch(bestScore: best, blinked: blinked))
                break
            }
        }

        sessionQueue.async { [weak self] in self?.session.stopRunning() }
        lock.lock(); defer { lock.unlock() }
        return (outcome ?? .failed("no outcome"), timings)
    }

    private func finish(_ o: Outcome) {
        lock.lock(); defer { lock.unlock() }
        guard active, outcome == nil else { return }
        outcome = o
        timings.decided = Date().timeIntervalSince(started)
        active = false
        done.signal()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        guard active, let embedder else { lock.unlock(); return }
        if timings.firstFrame == nil { timings.firstFrame = Date().timeIntervalSince(started) }
        let stop = shouldContinue
        lock.unlock()

        // Re-checked on every frame: the moment the screen unlocks, stop.
        if let why = stop() { finish(.cancelled(why)); return }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard case .face(let face) = analyzer.analyze(buffer), face.aligned else {
            lock.lock(); streak = 0; lock.unlock(); return
        }
        guard let probe = try? embedder.embed(face.crop) else { return }

        lock.lock()
        if timings.firstFace == nil { timings.firstFace = Date().timeIntervalSince(started) }
        let score = Similarity.best(probe, against: templates, embedder: embedder.identifier)
        blink.feed(face.eyeOpenness)
        bestScore = max(bestScore, score)
        streak = score >= threshold ? streak + 1 : 0
        let decided = streak >= requiredFrames && (!requireBlink || blink.blinked)
        lock.unlock()
        if decided { finish(.match(score: score)) }
    }

    private static func blankImage() -> CGImage? {
        let ctx = CGContext(data: nil, width: 112, height: 112, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.setFillColor(gray: 0.5, alpha: 1)
        ctx?.fill(CGRect(x: 0, y: 0, width: 112, height: 112))
        return ctx?.makeImage()
    }
}
