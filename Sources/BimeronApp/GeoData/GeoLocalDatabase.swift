import BimeronGeoData
import BimeronCoreCLI
import Foundation

struct GeoCatalogRetry {
    private var lastAttempt: GeoManifest?
    private var reading = false

    mutating func begin(_ manifest: GeoManifest, explicitRetry: Bool) -> Bool {
        guard !reading, explicitRetry || lastAttempt != manifest else { return false }
        lastAttempt = manifest
        reading = true
        return true
    }

    mutating func finish() { reading = false }

    mutating func revisit() { lastAttempt = nil }
}

/// GUI-only access to manifest metadata and local integrity checks.
struct GeoLocalDatabase: Sendable {
    struct InstalledCatalog: Sendable {
        let manifest: GeoManifest
        let groups: [GeoDataKind: Set<String>]
    }
    let read: @Sendable () async throws -> GeoManifest?
    let checkFiles: @Sendable (GeoManifest) async throws -> Void

    init(read: @escaping @Sendable () async throws -> GeoManifest?,
         checkFiles: @escaping @Sendable (GeoManifest) async throws -> Void) {
        self.read = read
        self.checkFiles = checkFiles
    }

    init(store: GeoPairStore) {
        self.init(read: { try await store.read() },
                  checkFiles: { manifest in _ = try await store.resolve(manifest) })
    }

    func checkCurrentFiles(_ manifest: GeoManifest) async throws {
        try await checkFiles(manifest)
        guard try await read()?.id == manifest.id else { throw GeoUpdateError.superseded }
    }

    static func applicationSupport() throws -> Self {
        Self(store: try applicationSupportStore())
    }

    static func applicationSupportCacheDirectory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return support.appendingPathComponent("Bimeron/GeoData", isDirectory: true)
    }

    private static func applicationSupportStore() throws -> GeoPairStore {
        let root = try applicationSupportCacheDirectory()
        let manager = GeoDataManager(cacheDirectory: root) { _, _ in throw GeoDataError.invalidSource }
        return GeoPairStore(manager: manager) { _ in throw GeoDataError.invalidSource }
    }

    static var routingFixtureEnabled: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["BIMERON_GEODATA_FIXTURE"] == "1"
        #else
        return false
        #endif
    }

    static func currentManifest(fixtureMode: Bool = false) async throws -> GeoManifest? {
        guard !routingFixtureEnabled, !fixtureMode,
              Bundle.main.url(forAuxiliaryExecutable: "bimeron-core") != nil else { return nil }
        return try await applicationSupportStore().read()
    }

    static func installedGroups(for manifest: GeoManifest,
                                fixtureMode: Bool = false) async throws -> InstalledCatalog? {
        guard !routingFixtureEnabled, !fixtureMode else { return nil }
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "bimeron-core") else { return nil }
        let cli = CoreCLI(executableURL: executable)
        let store = try applicationSupportStore()
        let groups = try await store.installedGroups { version, ip, site in
            guard version == manifest.id.uuidString else { throw GeoUpdateError.superseded }
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: directory) }
            var groups: [GeoDataKind: Set<String>] = [:]
            for (kind, bytes) in [(GeoDataKind.geoip, ip), (.geosite, site)] {
                try Task.checkCancellation()
                let file = directory.appendingPathComponent(kind.rawValue + ".dat")
                try bytes.write(to: file)
                groups[kind] = try await cli.geoDataGroups(kind: kind.rawValue, fileURL: file)
            }
            return groups
        }
        guard let groups, try await store.read() == manifest else { return nil }
        return InstalledCatalog(manifest: manifest, groups: groups)
    }

    static func catalog(for kind: GeoDataKind, installed: Set<String>?) -> [GeoGroup] {
        let suggested = GeoSuggestedCatalog.groups(for: kind)
        guard let installed else { return suggested }
        let metadata = Dictionary(uniqueKeysWithValues: suggested.map { ($0.id.lowercased(), $0) })
        return installed.sorted().map { id in GeoGroup(id: id, name: metadata[id.lowercased()]?.name ?? id, topic: metadata[id.lowercased()]?.topic ?? "") }
    }

}
