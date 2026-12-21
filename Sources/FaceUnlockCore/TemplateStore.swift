import Foundation

/// One enrolled face: a set of embeddings from different frames.
public struct FaceTemplate: Codable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var label: String
    public var embedder: String
    public var createdAt: Date = Date()
    public var embeddings: [[Float]]
}

/// Templates live in /var/db/macfaceunlock/<user>.json, owned by root, mode 0600.
/// Only root (i.e. `sudo faceunlock enroll`) can add or remove faces, so malware
/// running as you cannot enroll its own photo of someone else.
public struct TemplateStore {
    public let user: String
    public init(user: String) { self.user = user }

    private var url: URL {
        FaceUnlockConfig.storeDirectory.appendingPathComponent("\(user).json")
    }

    public func load() throws -> [FaceTemplate] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        try Self.checkOwnership(url)
        return try JSONDecoder().decode([FaceTemplate].self, from: Data(contentsOf: url))
    }

    public func save(_ templates: [FaceTemplate]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: FaceUnlockConfig.storeDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700, .ownerAccountID: 0])
        let data = try JSONEncoder().encode(templates)
        try data.write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: url.path)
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
