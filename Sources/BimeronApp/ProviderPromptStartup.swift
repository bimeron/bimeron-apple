import Foundation

/// Local startup lifetime. Only the authenticated transport can supply the provider scope.
@MainActor
struct ProviderPromptStartup {
    private struct Start {
        let configurationID: String
        let sessionID: ObjectIdentifier
        var owner: ProviderPromptChannel.OwnerProof?
    }

    private var start: Start?

    mutating func prepare(enabled: Bool, configurationID: String, sessionID: ObjectIdentifier) {
        start = enabled ? Start(configurationID: configurationID, sessionID: sessionID) : nil
    }

    mutating func admit(_ proof: ProviderPromptChannel.OwnerProof?, configurationID: String?,
                        sessionID: ObjectIdentifier?, connecting: Bool) -> ProviderPromptChannel.OwnerProof? {
        guard var start, connecting, start.configurationID == configurationID,
              start.sessionID == sessionID else {
            revoke()
            return nil
        }
        // A missing proof may precede enrollment. Its loss after enrollment ends this startup.
        guard let proof else {
            if start.owner != nil { revoke() }
            return nil
        }
        guard proof.sessionID == start.sessionID, start.owner == nil || start.owner == proof else {
            revoke()
            return nil
        }
        start.owner = proof
        self.start = start
        return proof
    }

    func owns(_ proof: ProviderPromptChannel.OwnerProof, configurationID: String?,
              sessionID: ObjectIdentifier?, connecting: Bool) -> Bool {
        connecting && start?.configurationID == configurationID && start?.sessionID == sessionID &&
            start?.owner == proof
    }

    mutating func revoke() { start = nil }
}
