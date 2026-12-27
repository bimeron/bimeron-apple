import CryptoKit
import Foundation

/// Wire value for Core's geodata_descriptor option. It identifies bytes and grants no cache access.
public struct GeoConnectionDescriptor: Codable, Equatable, Sendable {
    public static let optionKey = "geodata_descriptor"

    public let version: String
    public let geoIPHash: String
    public let geoSiteHash: String
    public let profileHash: String

    public func optionData() throws -> Data { try JSONEncoder().encode(self) }

    public func matches(version: String, profile: Data, geoip: Data, geosite: Data) -> Bool {
        let allowed = 1...GeoDataManager.maximumBytes
        return version == self.version && allowed.contains(geoip.count) && allowed.contains(geosite.count)
            && Self.digest(geoip) == geoIPHash && Self.digest(geosite) == geoSiteHash
            && Self.digest(profile) == profileHash
    }

    fileprivate static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension GeoPairStore {
    /// The caller validates the exact profile with Core and proves receiver access before using the option.
    public func prepareDescriptor(
        session: UUID, hasActiveGeoRules: Bool, profile: Data,
        validate: @Sendable (Data, Data, Data) async throws -> Void,
        verifyReceiver: @Sendable (GeoConnectionDescriptor) async throws -> Void
    ) async throws -> GeoConnectionDescriptor? {
        guard hasActiveGeoRules else { return nil }
        guard Int32(exactly: profile.count) != nil else { throw GeoDataError.invalidSize }
        let immutableProfile = profile.withUnsafeBytes { Data($0) }
        return try await withPreparedSnapshot(session: session, required: true) { snapshot in
            let (version, geoip, geosite) = try snapshot.withCorePair { ($0, $1, $2) }
            try await validate(immutableProfile, geoip, geosite)
            try Task.checkCancellation()
            guard let ipHash = snapshot.files[.geoip]?.sha256,
                  let siteHash = snapshot.files[.geosite]?.sha256 else { throw GeoDataError.invalidSource }
            let descriptor = GeoConnectionDescriptor(version: version, geoIPHash: ipHash, geoSiteHash: siteHash,
                                                     profileHash: GeoConnectionDescriptor.digest(immutableProfile))
            try await verifyReceiver(descriptor)
            return descriptor
        }?.1
    }
}
