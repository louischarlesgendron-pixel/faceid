import CoreGraphics
import CoreML
import Foundation
import Vision

/// Turns a face crop into an identity vector. Two crops of the same person
/// should give vectors with high cosine similarity.
public protocol FaceEmbedder {
    var identifier: String { get }
    func embed(_ face: CGImage) throws -> [Float]
}

public enum EmbedderError: Error { case noOutput, modelMissing(URL) }

/// Loads a face-recognition Core ML model (for example a MobileFaceNet or ArcFace
/// export) that takes one image input and returns one embedding multiarray.
/// No model ships with this repo; see docs/MODELS.md for options and licences.
public final class CoreMLFaceEmbedder: FaceEmbedder {
    public let identifier: String
    public let profile: ModelProfile
    private let request: VNCoreMLRequest

    public static let defaultModelURL = FaceUnlockConfig.storeDirectory.appendingPathComponent("FaceEmbedding.mlmodelc")

    public init(compiledModelURL: URL = CoreMLFaceEmbedder.defaultModelURL) throws {
        guard FileManager.default.fileExists(atPath: compiledModelURL.path) else {
            throw EmbedderError.modelMissing(compiledModelURL)
        }
        let model = try MLModel(contentsOf: compiledModelURL)
        let vnModel = try VNCoreMLModel(for: model)
        request = VNCoreMLRequest(model: vnModel)
        request.imageCropAndScaleOption = .scaleFill
        let meta = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String] ?? [:]
        // Templates are tied to this id, so swapping models never mixes incompatible embeddings.
        identifier = "coreml:" + (meta["faceunlock.model.id"] ?? compiledModelURL.lastPathComponent)
        profile = ModelProfile(metadata: meta)
    }

    public func embed(_ face: CGImage) throws -> [Float] {
        try VNImageRequestHandler(cgImage: face).perform([request])
        guard let obs = request.results?.first as? VNCoreMLFeatureValueObservation,
              let array = obs.featureValue.multiArrayValue else { throw EmbedderError.noOutput }
        return (0..<array.count).map { Float(truncating: array[$0]) }
    }
}

/// DEVELOPMENT ONLY. Apple's generic image feature print is not trained for
/// face identity, so it will confuse similar-looking people. It exists so the
/// pipeline can be exercised before a real model is installed.
public final class FeaturePrintEmbedder: FaceEmbedder {
    public let identifier = "vision-featureprint-dev"
    public init() {}

    public func embed(_ face: CGImage) throws -> [Float] {
        let request = VNGenerateImageFeaturePrintRequest()
        try VNImageRequestHandler(cgImage: face).perform([request])
        guard let fp = request.results?.first as? VNFeaturePrintObservation else { throw EmbedderError.noOutput }
        return fp.data.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    }
}

public enum Embedders {
    /// Real model if installed, otherwise the dev fallback (and says so).
    public static func best(allowDevFallback: Bool) throws -> FaceEmbedder {
        do { return try CoreMLFaceEmbedder() }
        catch EmbedderError.modelMissing(let url) where allowDevFallback {
            FileHandle.standardError.write(Data("warning: no face model at \(url.path); using the insecure dev fallback\n".utf8))
            return FeaturePrintEmbedder()
        }
    }
}

/// Per-model match thresholds, read from the Core ML model's metadata
/// (keys faceunlock.threshold.relaxed / standard / strict). Cosine scales differ a lot between models.
public struct ModelProfile: Sendable {
    public var relaxed: Float
    public var standard: Float
    public var strict: Float

    public static let fallback = ModelProfile(relaxed: 0.72, standard: 0.80, strict: 0.88)

    public init(relaxed: Float, standard: Float, strict: Float) {
        self.relaxed = relaxed; self.standard = standard; self.strict = strict
    }

    init(metadata: [String: String]) {
        func f(_ k: String) -> Float? { metadata["faceunlock.threshold.\(k)"].flatMap(Float.init) }
        let fb = ModelProfile.fallback
        self.init(relaxed: f("relaxed") ?? fb.relaxed, standard: f("standard") ?? fb.standard, strict: f("strict") ?? fb.strict)
    }

    /// Profile of the installed model, or the fallback when none is installed.
    public static func installed() -> ModelProfile {
        (try? CoreMLFaceEmbedder())?.profile ?? .fallback
    }

    public func threshold(_ s: FaceUnlockConfig.Strictness) -> Float {
        switch s { case .relaxed: relaxed; case .standard: standard; case .strict: strict }
    }

    public func nearest(to t: Float) -> FaceUnlockConfig.Strictness {
        FaceUnlockConfig.Strictness.allCases.min { abs(threshold($0) - t) < abs(threshold($1) - t) }!
    }
}
