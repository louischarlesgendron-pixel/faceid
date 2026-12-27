import Accelerate
import Foundation

public enum Similarity {
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        vDSP_svesq(a, 1, &na, vDSP_Length(a.count))
        vDSP_svesq(b, 1, &nb, vDSP_Length(b.count))
        let denom = sqrt(na) * sqrt(nb)
        return denom > 0 ? dot / denom : -1
    }

    /// Best score of a probe against every embedding of every template made with the same embedder.
    public static func best(_ probe: [Float], against templates: [FaceTemplate], embedder: String) -> Float {
        templates.filter { $0.embedder == embedder }
            .flatMap(\.embeddings)
            .map { cosine(probe, $0) }
            .max() ?? -1
    }
}

/// Decides when a live scan has seen enough. Used by both the lock screen and sudo.
///
/// The blink only counts when it comes from the face that matches. It is tracked inside one
/// unbroken run of frames that starts with a match, and is forgotten as soon as the face
/// disappears or stops looking like you. Otherwise someone could blink with their own face
/// and then hold up a photo of yours.
public struct MatchTracker: Sendable {
    /// Closed eyes lower the score a little, so a run survives a dip of this much below the
    /// threshold. A different person scores far lower than that.
    public static let blinkDip: Float = 0.2

    private let threshold: Float
    private let requiredFrames: Int
    private let requireBlink: Bool
    private var streak = 0
    private var inRun = false
    private var blink = BlinkDetector()
    public private(set) var bestScore: Float = -1
    public private(set) var sawFace = false

    public init(threshold: Float, requiredFrames: Int, requireBlink: Bool) {
        self.threshold = threshold; self.requiredFrames = requiredFrames; self.requireBlink = requireBlink
    }

    public var blinked: Bool { blink.blinked }

    /// No usable face in this frame, or more than one.
    public mutating func lostFace() {
        streak = 0; inRun = false; blink = BlinkDetector()
    }

    /// Feeds one frame. Returns true once the scan has succeeded.
    public mutating func feed(score: Float, eyeOpenness: Float?) -> Bool {
        sawFace = true
        bestScore = max(bestScore, score)
        guard score >= threshold || (inRun && score >= threshold - Self.blinkDip) else {
            lostFace()
            return false
        }
        inRun = true
        blink.feed(eyeOpenness)
        streak = score >= threshold ? streak + 1 : 0
        return streak >= requiredFrames && (!requireBlink || blink.blinked)
    }
}

/// Detects one blink: eyes open, then clearly closed, then open again.
/// Stops a still photo. Does NOT stop a video replay; see SECURITY.md.
public struct BlinkDetector: Sendable {
    private var maxOpen: Float = 0
    private var sawClosed = false
    public private(set) var blinked = false

    public init() {}

    public mutating func feed(_ openness: Float?) {
        guard let o = openness, !blinked else { return }
        maxOpen = max(maxOpen, o)
        guard maxOpen > 0.15 else { return }          // need a confident "open" baseline first
        if o < maxOpen * 0.55 { sawClosed = true }
        else if sawClosed && o > maxOpen * 0.8 { blinked = true }
    }
}
