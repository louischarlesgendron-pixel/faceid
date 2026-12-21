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

/// Detects one blink: eyes open, then clearly closed, then open again.
/// Stops a printed photo. Does NOT stop a video replay; see SECURITY.md.
public struct BlinkDetector {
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
