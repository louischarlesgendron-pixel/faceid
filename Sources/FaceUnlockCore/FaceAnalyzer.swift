import CoreImage
import CoreVideo
import Foundation
import Vision

/// One face found in one frame.
public struct FaceObservation {
    /// Face crop, padded and squared, ready for an embedder.
    public let crop: CGImage
    /// Mean eye openness ratio (height / width of the eye contour). Lower = more closed.
    public let eyeOpenness: Float?
    /// Head yaw in radians, if Vision reported it.
    public let yaw: Float?
}

public enum FaceAnalysisResult {
    case noFace
    case multipleFaces
    case face(FaceObservation)
}

/// Uses Apple's Vision framework for detection and landmarks.
/// Vision does NOT do identity recognition; that is the embedder's job.
public final class FaceAnalyzer {
    private let context = CIContext(options: [.useSoftwareRenderer: false])

    public init() {}

    public func analyze(_ pixelBuffer: CVPixelBuffer) -> FaceAnalysisResult {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        do { try handler.perform([request]) } catch { return .noFace }
        guard let faces = request.results, !faces.isEmpty else { return .noFace }
        // Refuse when more than one face is visible: avoids matching someone behind you.
        guard faces.count == 1, let face = faces.first else { return .multipleFaces }

        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        var box = VNImageRectForNormalizedRect(face.boundingBox, Int(extent.width), Int(extent.height))
        // Square + 20% padding.
        let side = max(box.width, box.height) * 1.2
        box = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
            .intersection(extent)
        guard !box.isEmpty, let crop = context.createCGImage(image.cropped(to: box), from: box) else { return .noFace }

        return .face(FaceObservation(crop: crop,
                                     eyeOpenness: Self.eyeOpenness(face.landmarks),
                                     yaw: face.yaw.map { Float(truncating: $0) }))
    }

    private static func eyeOpenness(_ landmarks: VNFaceLandmarks2D?) -> Float? {
        guard let l = landmarks?.leftEye, let r = landmarks?.rightEye else { return nil }
        func ratio(_ region: VNFaceLandmarkRegion2D) -> Float? {
            let pts = region.normalizedPoints
            guard pts.count >= 4 else { return nil }
            let xs = pts.map(\.x), ys = pts.map(\.y)
            let w = (xs.max()! - xs.min()!), h = (ys.max()! - ys.min()!)
            return w > 0 ? Float(h / w) : nil
        }
        guard let a = ratio(l), let b = ratio(r) else { return nil }
        return (a + b) / 2
    }
}
