import Foundation

/// Startup ownership exists only in memory and only for the exact submitted provider session.
@MainActor final class ProviderDiagnosticsStartup {
    struct Enrollment: Equatable {
        let configurationID: String
        let session: ObjectIdentifier
        let owner: Data
    }

    private let enabled: Bool
    private(set) var current: Enrollment?

    init(enabled: Bool = false) { self.enabled = enabled }

    @discardableResult
    func prepare(configurationID: String, session: AnyObject, options: inout [String: NSObject]) -> Enrollment? {
        revoke()
        guard enabled else { return nil }
        var random = SystemRandomNumberGenerator()
        let owner = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) })
        let enrollment = Enrollment(configurationID: configurationID, session: ObjectIdentifier(session), owner: owner)
        options["diagnostics_owner"] = owner as NSData
        current = enrollment
        return enrollment
    }

    func matches(_ enrollment: Enrollment, configurationID: String?, session: AnyObject) -> Bool {
        current == enrollment && enrollment.configurationID == configurationID && enrollment.session == ObjectIdentifier(session)
    }

    func revoke() { current = nil }
}
