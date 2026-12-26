import BimeronCoreCLI
import BimeronGeoData
import Foundation

extension GeoDatabaseServices {
    /// The caller explicitly selects the pinned release and supplies an offline test transport.
    static func providerFixture(cache: URL, provider: GeoReleaseProvider, pair: GeoReleaseProvider.Pair,
                                validate: @escaping GeoDataManager.Validator) -> Self {
        let store = providerStore(cache: cache, pair: pair, validate: validate)
        return Self(store: store, download: { _ in throw GeoDataError.invalidSource },
                    chooseFile: { _ in nil }, session: { nil }, restart: { _, _ in },
                    downloadPair: { try await provider.downloads(for: pair) })
    }

    nonisolated static func providerStore(cache: URL, pair: GeoReleaseProvider.Pair,
                                          validate: @escaping GeoDataManager.Validator) -> GeoPairStore {
        let manager = GeoDataManager(cacheDirectory: cache, validator: validate)
        return GeoPairStore(manager: manager, approvedDownloads: [.geoip: [pair.geoip], .geosite: [pair.geosite]]) {
            snapshot in
            for kind in GeoDataKind.allCases {
                if let file = snapshot.files[kind]?.file { try await validate(file, kind) }
            }
        }
    }

    /// The owner can inject the returned service into either database screen.
    /// Unsupported Core commands fail verification before any manifest publication.
    static func bundledProviderFixture(cache: URL, provider: GeoReleaseProvider,
                                       pair: GeoReleaseProvider.Pair, bundle: Bundle = .main) -> Self? {
        guard let executable = bundle.url(forAuxiliaryExecutable: "bimeron-core") else { return nil }
        let cli = CoreCLI(executableURL: executable)
        return providerFixture(cache: cache, provider: provider, pair: pair,
                               validate: nonemptyGroupValidator { file, kind in
            try await cli.geoDataGroups(kind: kind.rawValue, fileURL: file)
        })
    }

    nonisolated static func nonemptyGroupValidator(
        _ groups: @escaping @Sendable (URL, GeoDataKind) async throws -> Set<String>
    ) -> GeoDataManager.Validator {
        { file, kind in
            let ids = try await groups(file, kind)
            guard !ids.isEmpty else { throw GeoDataError.invalidSource }
        }
    }

    // Enable only after the bundle pin and ordinary-cache publication are accepted.
    static let liveProviderEnabled = false

    private static let providerGate = GeoProviderUpdateGate()

    static func configuredProvider() -> GeoAutomaticUpdate? {
        guard liveProviderEnabled, !GeoLocalDatabase.routingFixtureEnabled,
              let executable = Bundle.main.url(forAuxiliaryExecutable: "bimeron-core"),
              let cache = try? GeoLocalDatabase.applicationSupportCacheDirectory() else { return nil }
        let http = GeoURLSessionHTTP()
        let provider = GeoReleaseProvider { try await http.response(url: $0, limit: $1) }
        let cli = CoreCLI(executableURL: executable)
        let validate = nonemptyGroupValidator { file, kind in
            try await cli.geoDataGroups(kind: kind.rawValue, fileURL: file)
        }
        let reader = GeoPairStore(manager: GeoDataManager(cacheDirectory: cache, validator: validate)) { _ in }
        return GeoAutomaticUpdate(read: { try await reader.read() }, provider: provider,
                                  store: { pair in
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return providerStore(cache: cache, pair: pair, validate: validate)
        }, gate: providerGate)
    }
}
