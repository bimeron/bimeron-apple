import BimeronModel

enum GeoTunnelAdmission: Error {
    case unverifiedReceiver
    case ambiguousMatchers

    static func requireVerifiedAccess(for document: ConfigDocument) throws {
        guard try document.allowedIPsMode().usesRules else { return }
        let rules = document.activeRoutingMatchers
        guard !rules.contains(where: { $0.count > 1 }) else { throw Self.ambiguousMatchers }
        if rules.joined().contains(where: { $0 == "GeoIP" || $0 == "GeoSite" }) {
            throw Self.unverifiedReceiver
        }
    }
}
