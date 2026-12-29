import Foundation
import Testing
@testable import BimeronApp

@Test(arguments: [false, true])
@MainActor func coldProviderReadUsesOneRequestAndKeepsPollingBudget(explicitStart: Bool) async throws {
    let began = ContinuousClock.now
    var clock = began
    var reads = 0
    var starts = 0
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let data = try JSONEncoder().encode(TunnelAck(profile_id: owner.profileID, attempt_id: owner.attemptID,
                                               instance_id: owner.instanceID, state: .confirmed, reason: nil))
    let ack = SystemTunnelAck()
    do {
        let reply = try await SystemTunnelAck.readReply(
            startDeadline: explicitStart ? .init(end: began + .seconds(15)) : nil, now: { clock }) { end in
                reads += 1
                // Replay Tahoe's measured cold establish-IPC delay without sleeping.
                clock = began + .milliseconds(4763)
                guard clock < end else { throw CocoaError(.xpcConnectionInterrupted) }
                return data
            }
        try ack.accept(reply, id: owner.profileID.uuidString)
        #expect(ack.reader().cleanup(for: owner, disconnected: true) == .confirmed)
        // Stand in for dispatch after the same ownership gate; no retry is possible here.
        starts += 1
        #expect(explicitStart)
    } catch {
        #expect(!explicitStart)
    }
    #expect(reads == 1)
    #expect(starts == (explicitStart ? 1 : 0))
}

@Test(arguments: ["noResponse", "late", "foreignProfile", "foreignAttempt", "foreignInstance", "active", "signature", "expired", "empty", "malformed", "cancelled", "connected"])
@MainActor func coldProviderReadCannotAuthorizeUnconfirmedOrExpiredStart(outcome: String) async throws {
    let began = ContinuousClock.now
    var clock = began
    var reads = 0
    var starts = 0
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let ack = SystemTunnelAck()
    do {
        let reply = try await SystemTunnelAck.readReply(
            startDeadline: .init(end: began + .seconds(outcome == "expired" ? 3 : 15)), now: { clock }) { end in
                reads += 1
                if outcome == "signature" { throw NSError(domain: "NetworkExtensionErrorDomain", code: 6) }
                if outcome == "cancelled" { throw CancellationError() }
                if outcome == "empty" { return nil }
                if outcome == "malformed" { return Data("invalid".utf8) }
                if outcome == "noResponse" { throw CocoaError(.xpcConnectionInterrupted) }
                clock = outcome == "late" ? end : began + .milliseconds(4763)
                return try JSONEncoder().encode(TunnelAck(
                    profile_id: outcome == "foreignProfile" ? UUID() : owner.profileID,
                    attempt_id: outcome == "foreignAttempt" ? UUID() : owner.attemptID,
                    instance_id: outcome == "foreignInstance" ? UUID() : owner.instanceID, state: outcome == "active" ? .active : .confirmed, reason: nil))
            }
        try ack.accept(reply, id: owner.profileID.uuidString)
        guard ack.reader().cleanup(for: owner, disconnected: outcome != "connected") == .confirmed else {
            throw TunnelBarrierError.unconfirmed
        }
        starts += 1
    } catch {}
    #expect(reads == (outcome == "expired" ? 0 : 1))
    #expect(starts == 0)
}

@Test func startupDiagnosticsNeverIncludeForeignDomainsOrErrorPayloads() {
    let secret = "fixture-secret-profile-token.invalid"
    let hostile = NSError(domain: secret, code: 42, userInfo: [
        NSLocalizedDescriptionKey: secret, NSUnderlyingErrorKey: NSError(domain: secret, code: 99)])
    let line = TunnelOperationDiagnostic.failure(stage: .acknowledgement, error: hostile)
    #expect(line == "VPN stage=acknowledgement outcome=failed domain=other code=42")
    #expect(!line.contains(secret))
    let signature = NSError(domain: "NetworkExtensionErrorDomain", code: 6, userInfo: [NSLocalizedDescriptionKey: secret])
    #expect(TunnelOperationDiagnostic.failure(stage: .dispatch, error: signature)
        == "VPN stage=dispatch outcome=failed domain=NetworkExtensionErrorDomain code=6")
}

@Test @MainActor func providerMessageWithoutReplyExpiresOnTheProductionTimer() async throws {
    var sends = 0
    var lateReply: (@Sendable (Data?) -> Void)?
    let began = ContinuousClock.now
    do {
        _ = try await TunnelProviderMessage.read(until: began + .milliseconds(20)) { reply in
            sends += 1
            lateReply = reply
        }
        Issue.record("A missing provider response must time out")
    } catch {
        let failure = error as NSError
        #expect(failure.domain == NSCocoaErrorDomain)
        #expect(failure.code == CocoaError.xpcConnectionInterrupted.rawValue)
        #expect(ContinuousClock.now >= began + .milliseconds(20))
    }
    #expect(sends == 1)
    lateReply?(Data("late".utf8))
    await Task.yield()
}
