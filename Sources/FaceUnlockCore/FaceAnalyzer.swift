import CoreImage
import CoreVideo
import Foundation
import Vision

/// One face found in one frame.
public struct FaceObservation {
    /// 112x112 face aligned to the standard ArcFace 5-point template (eyes, nose, mouth corners),
    /// or a padded square crop when landmarks are unavailable.
    public let crop: CGImage
    /// True when `crop` is landmark-aligned. Unaligned crops are never used for matching.
    public let aligned: Bool
    /// Mean eye openness ratio (height / width of the eye contour). Lower = more closed.
    public let eyeOpenness: Float?
    /// Head yaw in radians, if Vision reported it.
    public let yaw: Float?
    /// Head pitch in radians, if Vision reported it.
    public let pitch: Float?
    /// Where the nose sits relative to the centre of all landmarks, in face-box units.
    /// Roughly (0,0) when looking straight at the camera; grows as the head turns.
    /// Used to drive the enrollment ring. Not mirrored.
    public let headOffset: CGPoint?
    /// Face size relative to the frame width (0...1). Used for "move closer" hints.
    public let relativeSize: CGFloat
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
        if let alignedCrop = align(image, face: face) {
            return .face(observation(face, crop: alignedCrop, aligned: true))
        }
        var box = VNImageRectForNormalizedRect(face.boundingBox, Int(extent.width), Int(extent.height))
        // Square + 20% padding.
        let side = max(box.width, box.height) * 1.2
        box = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
            .intersection(extent)
        guard !box.isEmpty, let crop = context.createCGImage(image.cropped(to: box), from: box) else { return .noFace }
        return .face(observation(face, crop: crop, aligned: false))
    }

    private func observation(_ face: VNFaceObservation, crop: CGImage, aligned: Bool) -> FaceObservation {
        FaceObservation(crop: crop, aligned: aligned,
                                     eyeOpenness: Self.eyeOpenness(face.landmarks),
                                     yaw: face.yaw.map { Float(truncating: $0) },
                                     pitch: face.pitch.map { Float(truncating: $0) },
                                     headOffset: Self.headOffset(face.landmarks),
                                     relativeSize: face.boundingBox.width)
    }

    // MARK: Alignment

    /// ArcFace reference points for a 112x112 crop, top-left origin.
    private static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]
    public static let alignedSize: CGFloat = 112

    /// Five landmarks in image coordinates (lower-left origin), ordered like `template`
    /// in image space: eye on the image's left, eye on the right, nose tip, mouth left, mouth right.
    private static func fivePoints(_ lm: VNFaceLandmarks2D?, imageSize: CGSize) -> [CGPoint]? {
        guard let lm, let le = lm.leftEye, let re = lm.rightEye, let nose = lm.nose, let lips = lm.outerLips else { return nil }
        func centroid(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        let e1 = centroid(le.pointsInImage(imageSize: imageSize))
        let e2 = centroid(re.pointsInImage(imageSize: imageSize))
        let nosePts = nose.pointsInImage(imageSize: imageSize).sorted { $0.y < $1.y }
        let lipPts = lips.pointsInImage(imageSize: imageSize)
        guard nosePts.count >= 2, let ml = lipPts.min(by: { $0.x < $1.x }), let mr = lipPts.max(by: { $0.x < $1.x }) else { return nil }
        let tip = centroid(Array(nosePts.prefix(2)))
        let (eyeL, eyeR) = e1.x < e2.x ? (e1, e2) : (e2, e1)
        return [eyeL, eyeR, tip, ml, mr]
    }

    /// Least-squares similarity transform (rotation, uniform scale, translation) from the
    /// detected landmarks to the template, applied with Core Image.
    private func align(_ image: CIImage, face: VNFaceObservation) -> CGImage? {
        let size = Self.alignedSize
        guard let src = Self.fivePoints(face.landmarks, imageSize: image.extent.size) else { return nil }
        // Template in Core Image's lower-left coordinate space.
        let dst = Self.template.map { CGPoint(x: $0.x, y: size - $0.y) }

        let n = CGFloat(src.count)
        let sMean = CGPoint(x: src.map(\.x).reduce(0, +) / n, y: src.map(\.y).reduce(0, +) / n)
        let dMean = CGPoint(x: dst.map(\.x).reduce(0, +) / n, y: dst.map(\.y).reduce(0, +) / n)
        // Treat points as complex numbers: d = a·s + b, a = Σ d'·conj(s') / Σ |s'|².
        var num = (re: CGFloat(0), im: CGFloat(0)), den = CGFloat(0)
        for (s, d) in zip(src, dst) {
            let sx = s.x - sMean.x, sy = s.y - sMean.y, dx = d.x - dMean.x, dy = d.y - dMean.y
            num.re += dx * sx + dy * sy
            num.im += dy * sx - dx * sy
            den += sx * sx + sy * sy
        }
        guard den > 1 else { return nil }
        let ar = num.re / den, ai = num.im / den
        let tx = dMean.x - (ar * sMean.x - ai * sMean.y)
        let ty = dMean.y - (ai * sMean.x + ar * sMean.y)
        let t = CGAffineTransform(a: ar, b: ai, c: -ai, d: ar, tx: tx, ty: ty)

        let out = CGRect(x: 0, y: 0, width: size, height: size)
        let warped = image.clampedToExtent().transformed(by: t).cropped(to: out)
        return context.createCGImage(warped, from: out)
    }

    private static func headOffset(_ landmarks: VNFaceLandmarks2D?) -> CGPoint? {
        guard let nose = landmarks?.nose?.normalizedPoints, !nose.isEmpty,
              let all = landmarks?.allPoints?.normalizedPoints, !all.isEmpty else { return nil }
        func centroid(_ pts: [CGPoint]) -> CGPoint {
            CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count), y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
        }
        let n = centroid(nose), c = centroid(all)
        return CGPoint(x: n.x - c.x, y: n.y - c.y)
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
