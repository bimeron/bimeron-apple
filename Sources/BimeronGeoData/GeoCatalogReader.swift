import Foundation

/// A host-supplied offline reader of the exact GeoIP and GeoSite buffers.
public typealias GeoCatalogReader = @Sendable (String, Data, Data) async throws -> [GeoDataKind: Set<String>]

extension GeoPairStore {
    /// Returns installed IDs only if the same complete pair survives the read.
    public func installedGroups(using reader: GeoCatalogReader) async throws -> [GeoDataKind: Set<String>]? {
        guard let manifest = try read(), manifest.geoip != nil, manifest.geosite != nil else { return nil }
        let required = Set(GeoDataKind.allCases)
        let pin = try resolve(manifest, required: required)
        let input = try pin.withCorePair { ($0, $1, $2) }
        let groups = try await reader(input.0, input.1, input.2)
        try Task.checkCancellation()
        guard try read() == manifest else { throw GeoUpdateError.superseded }
        _ = try resolve(manifest, required: required)
        guard try read() == manifest else { throw GeoUpdateError.superseded }
        guard Set(groups.keys) == required else { throw GeoDataError.invalidSource }
        return groups
    }
}
