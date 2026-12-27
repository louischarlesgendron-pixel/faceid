import Foundation

/// One enrolled face: a set of embeddings from different frames.
public struct FaceTemplate: Codable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var label: String
    public var embedder: String
    public var createdAt: Date = Date()
    public var embeddings: [[Float]]

    public init(label: String, embedder: String, embeddings: [[Float]]) {
        self.label = label; self.embedder = embedder; self.embeddings = embeddings
    }
}

public struct FaceSummary: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var createdAt: Date
    public var frames: Int
}

/// Handed from the app to `sudo faceunlock import`. Written to a temp file, deleted after import.
public struct EnrollmentPayload: Codable, Sendable {
    public var label: String
    public var embedder: String
    public var embeddings: [[Float]]
    public init(label: String, embedder: String, embeddings: [[Float]]) {
        self.label = label; self.embedder = embedder; self.embeddings = embeddings
    }
}

/// Handed from the app to `sudo faceunlock score` for the in-app recognition test.
public struct ProbePayload: Codable, Sendable {
    public var embedder: String
    public var embeddings: [[Float]]
    public var blinked: Bool
    public init(embedder: String, embeddings: [[Float]], blinked: Bool) {
        self.embedder = embedder; self.embeddings = embeddings; self.blinked = blinked
    }
}

public struct ScoreResult: Codable, Sendable {
    public var bestScore: Float
    public var threshold: Float
    public var blinkRequired: Bool
    public var blinked: Bool
    public init(bestScore: Float, threshold: Float, blinkRequired: Bool, blinked: Bool) {
        self.bestScore = bestScore; self.threshold = threshold
        self.blinkRequired = blinkRequired; self.blinked = blinked
    }
    public var wouldUnlock: Bool { bestScore >= threshold && (!blinkRequired || blinked) }
}

extension JSONDecoder {
    public static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
extension JSONEncoder {
    public static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
}

/// Templates live in /var/db/macfaceunlock/<user>.json, owned by root, mode 0600.
/// Only root (i.e. `sudo faceunlock enroll`) can add or remove faces, so malware
/// running as you cannot enroll its own photo of someone else.
public struct TemplateStore {
    public let user: String
    public init(user: String) { self.user = user }

    public static func isValidUser(_ user: String) -> Bool {
        user.range(of: "^[A-Za-z0-9_][A-Za-z0-9._-]*\\z", options: .regularExpression) != nil
    }

    private var url: URL {
        FaceUnlockConfig.storeDirectory.appendingPathComponent("\(user).json")
    }

    /// World-readable summary (labels and dates, no embeddings) so the app can list faces without root.
    public var indexURL: URL {
        FaceUnlockConfig.storeDirectory.appendingPathComponent("\(user).index.json")
    }

    public func loadIndex() -> [FaceSummary] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder.iso.decode([FaceSummary].self, from: data)) ?? []
    }

    public func load() throws -> [FaceTemplate] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        try Self.checkOwnership(url)
        return try JSONDecoder().decode([FaceTemplate].self, from: Data(contentsOf: url))
    }

    public func save(_ templates: [FaceTemplate]) throws {
        let fm = FileManager.default
        // Directory is 0755 so the app can read the face model and the index; templates stay 0600.
        try fm.createDirectory(at: FaceUnlockConfig.storeDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755, .ownerAccountID: 0])
        let data = try JSONEncoder().encode(templates)
        try data.write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: url.path)
        // Let this one user (not others, not anyone else in "staff") READ their own templates,
        // so the lock-screen helper running as them can match. Writing still needs root.
        Self.grantRead(to: user, path: url.path)

        let index = templates.map { FaceSummary(id: $0.id, label: $0.label, createdAt: $0.createdAt, frames: $0.embeddings.count) }
        try JSONEncoder.iso.encode(index).write(to: indexURL, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: indexURL.path)
    }

    static func grantRead(to user: String, path: String) {
        guard user != "root", isValidUser(user) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/chmod")
        p.arguments = ["+a", "\(user) allow read", path]
        // waitUntilExit() on a process that never started would crash.
        do { try p.run(); p.waitUntilExit() } catch {}
    }

    public static func checkOwnership(_ url: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let owner = (attrs[.ownerAccountID] as? NSNumber)?.intValue
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        guard owner == 0, perms & 0o022 == 0 else { throw StoreError.insecurePermissions(url.path) }
    }

    public enum StoreError: Error, CustomStringConvertible {
        case insecurePermissions(String)
        public var description: String {
            switch self { case .insecurePermissions(let p): return "\(p) must be owned by root and not writable by others." }
        }
    }
}
