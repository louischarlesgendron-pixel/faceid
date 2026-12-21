import Foundation

/// Tunables. Defaults lean towards refusing a match: a false reject costs a Touch ID tap,
/// a false accept costs your account.
public struct FaceUnlockConfig: Codable, Sendable {
    /// Cosine similarity a probe must reach against the best enrolled template.
    public var matchThreshold: Float = 0.80
    /// Hard ceiling on how long verification may run before giving up (seconds).
    public var timeout: TimeInterval = 3.0
    /// Number of consecutive matching frames required.
    public var requiredMatchingFrames: Int = 3
    /// Require a blink during verification (cheap defence against a printed photo).
    public var requireBlink: Bool = true
    /// Frames captured per enrollment.
    public var enrollmentFrames: Int = 15

    public init() {}

    /// Root-owned so a normal user process can't swap in an attacker's face.
    public static let storeDirectory = URL(fileURLWithPath: "/var/db/macfaceunlock", isDirectory: true)
    public static var configURL: URL { storeDirectory.appendingPathComponent("config.json") }

    public static func load() -> FaceUnlockConfig {
        guard let data = try? Data(contentsOf: configURL),
              let cfg = try? JSONDecoder().decode(FaceUnlockConfig.self, from: data) else {
            return FaceUnlockConfig()
        }
        return cfg
    }

    /// Root only. The directory is created world-readable so the app can show current settings.
    public func save() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.storeDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755, .ownerAccountID: 0])
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: Self.configURL, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: Self.configURL.path)
    }

    /// Named presets the app shows instead of a raw number.
    public enum Strictness: String, CaseIterable, Codable, Sendable {
        case relaxed, standard, strict
        public var threshold: Float { switch self { case .relaxed: 0.72; case .standard: 0.80; case .strict: 0.88 } }
        public static func nearest(to t: Float) -> Strictness {
            allCases.min(by: { abs($0.threshold - t) < abs($1.threshold - t) })!
        }
    }
}
