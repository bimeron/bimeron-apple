import BimeronSSHAuth
import Foundation
import Testing
@testable import BimeronApp

@MainActor
struct ProviderPromptStartupTests {
    @Test func startupRequiresGateAndVerifiedPeerBeforePolling() throws {
        let session = NSObject()
        let sessionID = ObjectIdentifier(session)
        let proof = try owner(sessionID)
        var startup = ProviderPromptStartup()
        startup.prepare(enabled: false, configurationID: "one", sessionID: sessionID)
        #expect(startup.admit(proof, configurationID: "one", sessionID: sessionID, connecting: true) == nil)

        startup.prepare(enabled: true, configurationID: "one", sessionID: sessionID)
        #expect(startup.admit(nil, configurationID: "one", sessionID: sessionID, connecting: true) == nil)
        #expect(startup.admit(proof, configurationID: "one", sessionID: sessionID, connecting: true) == proof)
        #expect(startup.owns(proof, configurationID: "one", sessionID: sessionID, connecting: true))
    }

    @Test(arguments: ["peer-loss", "different-attempt", "completed", "manager-replacement"])
    func revocationCannotReopenOriginalStartup(reason: String) throws {
        let session = NSObject()
        let sessionID = ObjectIdentifier(session)
        let proof = try owner(sessionID)
        let replacement = try owner(sessionID)
        var startup = ProviderPromptStartup()
        startup.prepare(enabled: true, configurationID: "one", sessionID: sessionID)
        #expect(startup.admit(proof, configurationID: "one", sessionID: sessionID, connecting: true) == proof)

        let candidate = reason == "peer-loss" ? nil : (reason == "different-attempt" ? replacement : proof)
        let configuration = reason == "manager-replacement" ? "two" : "one"
        #expect(startup.admit(candidate, configurationID: configuration, sessionID: sessionID,
                              connecting: reason != "completed") == nil)
        #expect(!startup.owns(proof, configurationID: "one", sessionID: sessionID, connecting: true))
        #expect(startup.admit(proof, configurationID: "one", sessionID: sessionID, connecting: true) == nil)
    }

    @Test(arguments: ["ssh", "ssconf"])
    func verifiedStartupDropsOfflineSnapshotAfterPeerRevocation(kind: String) async throws {
        let session = NSObject()
        let sessionID = ObjectIdentifier(session)
        let attempt = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let scope = try SSHAuthScope(attempt: attempt, instance: "fixture", session: "one")
        let proof = ProviderPromptChannel.OwnerProof(sessionID: sessionID, scope: scope)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let snapshot = try Data(contentsOf: root.appending(path: "fixtures/provider-prompt-wire/\(kind)-pending.json"))
        var startup = ProviderPromptStartup()
        startup.prepare(enabled: true, configurationID: "one", sessionID: sessionID)
        let admitted = startup.admit(proof, configurationID: "one", sessionID: sessionID, connecting: true)
        #expect(admitted == proof)

        var peer: ProviderPromptChannel.OwnerProof? = proof
        var pollCount = 0
        let channel = ProviderPromptChannel(scope: scope, isCurrentOwner: {
            peer == proof && startup.owns(proof, configurationID: "one", sessionID: sessionID, connecting: true)
        }, canCancelOwnedAttempt: { peer == proof }, exchange: { frame in
            #expect(frame.starts(with: Data("prompt_pending\n".utf8)))
            pollCount += 1
            if pollCount == 2 {
                peer = nil
                startup.revoke()
            }
            return snapshot
        })
        try await channel.poll(guiAvailable: true)
        #expect(channel.presentation.pending != nil)
        await #expect(throws: ProviderPromptChannel.Failure.unavailable) {
            try await channel.poll(guiAvailable: true)
        }
        try await channel.poll(guiAvailable: true)
        #expect(channel.isClosed)
        #expect(channel.presentation.pending == nil)
        #expect(pollCount == 2)
    }

    private func owner(_ sessionID: ObjectIdentifier) throws -> ProviderPromptChannel.OwnerProof {
        let scope = try SSHAuthScope(attempt: UUID(), instance: "fixture", session: "one")
        return ProviderPromptChannel.OwnerProof(sessionID: sessionID, scope: scope)
    }
}
