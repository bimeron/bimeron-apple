import CryptoKit
import Darwin
import Foundation

public struct GeoRelease: Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable { case loyalsoldier, custom }
    public let origin: Origin
    public let source: GeoDataSource
    public let license: String
    public let version: String

    public init(origin: Origin, source: GeoDataSource, license: String, version: String) {
        self.origin = origin
        self.source = source
        self.license = license
        self.version = version
    }
}

public enum GeoManifestExpectation: Sendable {
    case any
    case unchanged(GeoManifest?)
}

public enum GeoChange: Sendable {
    case keep, disable
    case download(GeoRelease, any GeoDataTransport)
    case local(GeoRelease, URL)
}

public struct GeoManifest: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let release: GeoRelease
        public let verifiedAt: Date
    }

    public let id: UUID
    public let geoip: Entry?
    public let geosite: Entry?

    public subscript(kind: GeoDataKind) -> Entry? {
        kind == .geoip ? geoip : geosite
    }

    public static let checkInterval: TimeInterval = 3600

    /// A reminder only. No transport is opened by a timer.
    public func due(at now: Date) -> [GeoDataKind] {
        GeoDataKind.allCases.filter { kind in
            guard let entry = self[kind], entry.release.origin == .loyalsoldier else { return false }
            return now.timeIntervalSince(entry.verifiedAt) >= 24 * Self.checkInterval
        }
    }
}

public struct GeoSnapshot: Sendable, Equatable {
    public let manifest: GeoManifest
    public let files: [GeoDataKind: GeoDataInventory]
}

public enum GeoUpdateError: LocalizedError, Equatable {
    public var errorDescription: String? {
        switch self {
        case .busy: "A database update is already running."
        case .superseded: "The databases changed during verification. Check again."
        case .missingDatabase(let kind):
            "An active rule requires \(kind == .geoip ? "GeoIP" : "GeoSite"). Install the database or disable the rule before connecting."
        }
    }

    case busy
    case superseded
    case missingDatabase(GeoDataKind)
}

/// Use one writer per cache. Readers receive the validated manifest by value.
public actor GeoPairStore {
    private let manager: GeoDataManager
    private let validatePair: @Sendable (GeoSnapshot) async throws -> Void
    private let approvedDownloads: [GeoDataKind: [GeoRelease]]
    private struct SessionPin {
        let snapshot: GeoSnapshot
        let generation = UUID()
    }

    private var sessionPins: [UUID: SessionPin] = [:]
    private var preparingSessions: Set<UUID> = []
    private var current: URL { manager.cacheDirectory.appendingPathComponent("current.json") }

    public init(manager: GeoDataManager, approvedDownloads: [GeoDataKind: [GeoRelease]] = [:],
                validatePair: @escaping @Sendable (GeoSnapshot) async throws -> Void) {
        self.manager = manager
        self.approvedDownloads = approvedDownloads
        self.validatePair = validatePair
    }

    public func read() throws -> GeoManifest? {
        do {
            return try JSONDecoder().decode(GeoManifest.self, from: Data(contentsOf: current))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    /// The extension resolves the supplied pin even after another update.
    public func resolve(_ pin: GeoManifest, required: Set<GeoDataKind> = []) throws -> GeoSnapshot {
        var files = [GeoDataKind: GeoDataInventory]()
        for kind in GeoDataKind.allCases {
            guard let entry = pin[kind] else {
                if required.contains(kind) { throw GeoUpdateError.missingDatabase(kind) }
                continue
            }
            let digest = entry.release.source.sha256
            guard digest.utf8.count == 64, digest.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { throw GeoDataError.invalidSource }
            let directory = manager.cacheDirectory.appendingPathComponent(digest)
            let file = directory.appendingPathComponent(kind.rawValue + ".dat")
            if required.contains(kind), !FileManager.default.fileExists(atPath: file.path) {
                throw GeoUpdateError.missingDatabase(kind)
            }
            guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
            else { throw GeoDataError.unsafeFile }
            let inventory = try manager.inventory(file: file, kind: kind)
            guard inventory.sha256 == digest else { throw GeoDataError.checksumMismatch }
            files[kind] = inventory
        }
        return GeoSnapshot(manifest: pin, files: files)
    }

    public func verifyCurrent() async throws -> GeoSnapshot {
        guard let pin = try read() else { throw GeoUpdateError.missingDatabase(.geoip) }
        let snapshot = try resolve(pin)
        try await validatePair(snapshot)
        guard try read()?.id == pin.id else { throw GeoUpdateError.superseded }
        return try resolve(pin)
    }

    public func update(geoip: GeoChange, geosite: GeoChange,
                       expecting expectation: GeoManifestExpectation = .any) async throws -> GeoSnapshot {
        let directory = open(manager.cacheDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw GeoDataError.fileSystem(errno) }
        defer { close(directory) }
        guard flock(directory, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw GeoUpdateError.busy }
            throw GeoDataError.fileSystem(errno)
        }
        let previous = try read()
        if case .unchanged(let expected) = expectation, previous != expected {
            throw GeoUpdateError.superseded
        }
        let ip = try await prepare(geoip, .geoip, previous?.geoip)
        let site = try await prepare(geosite, .geosite, previous?.geosite)
        let pin = GeoManifest(id: UUID(), geoip: ip, geosite: site)
        let snapshot = try resolve(pin)
        try await validatePair(snapshot)
        guard try resolve(pin) == snapshot else { throw GeoDataError.checksumMismatch }
        let data = try JSONEncoder().encode(pin)
        if case .unchanged = expectation, try read() != previous {
            throw GeoUpdateError.superseded
        }
        try Task.checkCancellation()
        try data.write(to: current, options: .atomic)
        return snapshot
    }

    private func prepare(_ change: GeoChange, _ kind: GeoDataKind,
                         _ previous: GeoManifest.Entry?) async throws -> GeoManifest.Entry? {
        switch change {
        case .keep: return previous
        case .disable: return nil
        case let .download(release, transport):
            guard release.origin == .loyalsoldier,
                  approvedDownloads[kind]?.contains(release) == true else { throw GeoDataError.invalidSource }
            _ = try await manager.download(source: release.source, kind: kind, transport: transport)
            return .init(release: release, verifiedAt: Date())
        case let .local(release, file):
            guard release.origin == .custom else { throw GeoDataError.invalidSource }
            _ = try await manager.importLocalFile(file, source: release.source, kind: kind)
            return .init(release: release, verifiedAt: Date())
        }
    }
}

extension GeoPairStore {
    public func pinConnection(session: UUID, hasActiveGeoRules: Bool) throws -> GeoSnapshot? {
        guard hasActiveGeoRules else { return nil }
        if let pin = sessionPins[session] { return pin.snapshot }
        guard let snapshot = try connectionSnapshot(hasActiveGeoRules: true) else { return nil }
        sessionPins[session] = SessionPin(snapshot: snapshot)
        return snapshot
    }

    /// The caller verifies that the receiving process can resolve this exact pin.
    public func prepareConnection(session: UUID, hasActiveGeoRules: Bool,
                                  verifyAccess: @Sendable (GeoSnapshot) async throws -> Void) async throws -> GeoSnapshot? {
        try await withPreparedSnapshot(session: session, required: hasActiveGeoRules, verifyAccess)?.0
    }

    func withPreparedSnapshot<Value: Sendable>(
        session: UUID, required: Bool, _ prepare: @Sendable (GeoSnapshot) async throws -> Value
    ) async throws -> (GeoSnapshot, Value)? {
        guard required else { return nil }
        guard preparingSessions.insert(session).inserted else { throw GeoUpdateError.busy }
        defer { preparingSessions.remove(session) }
        try Task.checkCancellation()
        let createdPin = sessionPins[session] == nil
        guard let snapshot = try pinConnection(session: session, hasActiveGeoRules: true),
              let generation = sessionPins[session]?.generation else { return nil }
        do {
            let value = try await prepare(snapshot)
            try Task.checkCancellation()
            guard sessionPins[session]?.generation == generation else {
                throw GeoUpdateError.superseded
            }
            return (snapshot, value)
        } catch {
            if createdPin, sessionPins[session]?.generation == generation {
                releaseConnection(session: session)
            }
            throw error
        }
    }

    public func releaseConnection(session: UUID) {
        sessionPins.removeValue(forKey: session)
    }

    /// Core requires the full pair even when a rule references only one kind.
    public func connectionSnapshot(hasActiveGeoRules: Bool) throws -> GeoSnapshot? {
        guard hasActiveGeoRules else { return nil }
        guard let pin = try read() else { throw GeoUpdateError.missingDatabase(.geoip) }
        return try resolve(pin, required: Set(GeoDataKind.allCases))
    }
}

extension GeoSnapshot {
    /// Pass these bytes and the version to C04's GeoDataSnapshot initializer.
    public func withCorePair<Result>(_ consume: (String, Data, Data) throws -> Result) throws -> Result {
        guard let ip = files[.geoip] else { throw GeoUpdateError.missingDatabase(.geoip) }
        guard let site = files[.geosite] else { throw GeoUpdateError.missingDatabase(.geosite) }
        func checkedBytes(_ item: GeoDataInventory) throws -> Data {
            let handle = try FileHandle(forReadingFrom: item.file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: item.byteCount + 1) ?? Data()
            guard data.count == item.byteCount,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == item.sha256
            else { throw GeoDataError.checksumMismatch }
            return data
        }
        return try consume(manifest.id.uuidString, checkedBytes(ip), checkedBytes(site))
    }
}
