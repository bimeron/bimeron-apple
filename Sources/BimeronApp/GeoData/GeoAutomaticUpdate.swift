import BimeronGeoData
import Foundation

actor GeoProviderUpdateGate {
    private var running = false

    func run<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async throws -> Value {
        guard !running else { throw GeoUpdateError.busy }
        running = true
        defer { running = false }
        return try await operation()
    }
}

/// Manual and automatic provider updates use the same release selection and CAS.
struct GeoAutomaticUpdate: Sendable {
    enum Result: Sendable { case notDue, upToDate, published(GeoManifest) }

    let read: @Sendable () async throws -> GeoManifest?
    let provider: GeoReleaseProvider
    let store: @Sendable (GeoReleaseProvider.Pair) throws -> GeoPairStore
    var gate = GeoProviderUpdateGate()

    func check(at now: Date) async throws -> Result {
        try await gate.run { try await update(dueAt: now) }
    }

    func updateNow() async throws -> Result {
        try await gate.run { try await update(dueAt: nil) }
    }

    private func update(dueAt now: Date?) async throws -> Result {
        try Task.checkCancellation()
        let current = try await read()
        if let now, current?.due(at: now).isEmpty != false { return .notDue }
        let eligible = GeoDataKind.allCases.filter { kind in
            guard let entry = current?[kind] else { return now == nil }
            return entry.release.origin == .loyalsoldier
        }
        guard !eligible.isEmpty else { return .upToDate }
        let knownTags = eligible.compactMap { current?[$0]?.release.version }
        let oldest = knownTags.count == eligible.count ? knownTags.min(by: Self.isOlder) : nil
        let pair: GeoReleaseProvider.Pair
        do {
            pair = try await provider.release(knownTag: oldest)
        } catch GeoReleaseProviderError.notNewer {
            try Task.checkCancellation()
            return .upToDate
        }
        let kinds = Set(eligible.filter { kind in
            guard let previous = current?[kind]?.release.version else { return true }
            return Self.isOlder(previous, pair.geoip.version)
        })
        guard !kinds.isEmpty else { return .upToDate }
        guard try await read() == current else { throw GeoUpdateError.superseded }
        let changes = try await provider.downloads(for: pair, kinds: kinds)
        try Task.checkCancellation()
        let result = try await store(pair).update(geoip: changes.geoip, geosite: changes.geosite,
                                                  expecting: .unchanged(current))
        return .published(result.manifest)
    }

    private static func isOlder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.numeric, .literal]) == .orderedAscending
    }
}
