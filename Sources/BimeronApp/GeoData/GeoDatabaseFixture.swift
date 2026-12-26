#if DEBUG
import BimeronGeoData
import Foundation

final class GeoDatabaseFixture: Sendable {
    private let root: URL
    private let input: URL
    private let custom: GeoRelease
    private let bundled: GeoRelease
    let store: GeoPairStore
    private let pauseDownload: @Sendable () async throws -> Void

    init(pauseDownload: @escaping @Sendable () async throws -> Void = {
        try await Task.sleep(for: .seconds(2))
    }) throws {
        self.pauseDownload = pauseDownload
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = root.appendingPathComponent("sample.dat")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            try Data("GeoData fixture".utf8).write(to: input)
            let manager = GeoDataManager(cacheDirectory: root) { file, _ in
                guard try Data(contentsOf: file) == Data("GeoData fixture".utf8) else {
                    throw GeoDataError.invalidSource
                }
            }
            let source = GeoDataSource(provenance: "Synthetic fixture", checksumProvenance: "Fixture bytes",
                                       sha256: try manager.inventory(file: input, kind: .geoip).sha256)
            custom = GeoRelease(origin: .custom, source: source, license: "Fixture", version: "1")
            let bundled = GeoRelease(origin: .loyalsoldier, source: source, license: "Fixture", version: "1")
            self.bundled = bundled
            self.root = root
            self.input = input
            store = GeoPairStore(manager: manager, approvedDownloads: [.geoip: [bundled], .geosite: [bundled]]) { _ in }
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @MainActor var services: GeoDatabaseServices {
        GeoDatabaseServices(store: store, download: { _ in (self.bundled, FixtureTransport(pause: self.pauseDownload)) },
                            chooseFile: { _ in (self.custom, self.input) }, session: { nil },
                            restart: { _, _ in })
    }

    func importPair() async throws -> GeoSnapshot {
        try await store.update(geoip: .local(custom, input), geosite: .local(custom, input))
    }
}

private actor FixtureTransport: GeoDataTransport {
    private var sent = false
    private let pause: @Sendable () async throws -> Void

    init(pause: @escaping @Sendable () async throws -> Void) { self.pause = pause }

    func nextChunk(maxBytes: Int) async throws -> Data? {
        guard !sent else { return nil }
        try await pause()
        try Task.checkCancellation()
        sent = true
        return Data("GeoData fixture".utf8)
    }
}
#endif
