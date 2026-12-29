import Foundation

// Deliberately excludes descriptions, userInfo, configuration identifiers and provider payloads.
struct TunnelOperationDiagnostic {
    enum Stage: String {
        case admission, managers, acknowledgement, predecessor, profile, credential
        case save, reload, revalidate, options, dispatch, disconnect
    }

    static func failure(stage: Stage, error: Error) -> String {
        let value = error as NSError
        let domains = ["NEVPNErrorDomain", "NetworkExtensionErrorDomain", "NSCocoaErrorDomain",
                       "NSOSStatusErrorDomain", "Bimeron"]
        let domain: String
        if error is TunnelBarrierError { domain = "unconfirmed" }
        else if error is CancellationError { domain = "cancelled" }
        else { domain = domains.contains(value.domain) ? value.domain : "other" }
        return "VPN stage=\(stage.rawValue) outcome=failed domain=\(domain) code=\(value.code)"
    }
}
