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
}
