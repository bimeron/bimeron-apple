import Foundation
import Testing
@testable import BimeronApp

@Test @MainActor func controllerBlocksRecoveryWhenOwnerCannotBeVerified() throws {
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let reader = TunnelAckReader { _ in nil }
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader, issueTicket: { _ in
        Issue.record("Recovery must not issue an enrollment ticket")
    })
    let original = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    controller.observeCleanup(hasManager: true, configurationID: original.configurationID,
                              active: false, disconnected: true, staged: nil, stopping: original)
    #expect(controller.cleanup == .unknown)
    #expect(controller.cleanupBlocker == .ownerUnverified)
    let observed = try #require(controller.stopTarget)
    #expect(observed.identity == nil)
    for expected in [original, observed] {
        #expect(throws: TunnelBarrierError.self) {
            try controller.recoverSavedPredecessor(expected: expected, staged: nil,
                                                    stopping: nil, disconnected: true)
        }
    }
    #expect(controller.cleanup == .unknown)
}

@Test @MainActor func controllerAllowsRetryOnlyForDisconnectedUnadmittedInitial() throws {
    let id = UUID().uuidString
    let reader = TunnelAckReader { $0 == .initial ? Data(id.utf8) : nil }
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader, issueTicket: { _ in
        Issue.record("Retry must not issue another enrollment ticket")
    })
    controller.observeCleanup(hasManager: true, configurationID: id,
                              active: false, disconnected: true, staged: nil, stopping: nil)
    #expect(controller.cleanup == nil)
    #expect(controller.cleanupBlocker == nil)
    #expect(controller.stopTarget == nil)

    controller.observeCleanup(hasManager: true, configurationID: id,
                              active: false, disconnected: false, staged: nil, stopping: nil)
    #expect(controller.cleanup == .unknown)
    #expect(controller.cleanupBlocker == .ownerUnverified)
}

@Test @MainActor func controllerClearsStaleConfirmedRecordWithoutManager() throws {
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let current = try JSONEncoder().encode(TunnelAck(profile_id: owner.profileID, attempt_id: owner.attemptID,
                                                    instance_id: owner.instanceID, state: .confirmed, reason: nil))
    let reader = TunnelAckReader { account in
        switch account {
        case .current: current
        case .enrolled: Data("1".utf8)
        case .initial: nil
        }
    }
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader, issueTicket: { _ in
        Issue.record("Stale confirmed record must not issue a ticket")
    })
    controller.observeCleanup(hasManager: false, configurationID: String?.none,
                              active: false, disconnected: true, staged: TunnelStopTarget?.none, stopping: TunnelStopTarget?.none)
    #expect(controller.cleanup == nil)
    #expect(controller.cleanupBlocker == nil)
    #expect(controller.stopTarget == nil)
}

@Test @MainActor func controllerRecoversOnlyVerifiedStagedSave() throws {
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let current = try JSONEncoder().encode(TunnelAck(profile_id: owner.profileID, attempt_id: owner.attemptID,
                                                    instance_id: owner.instanceID, state: .confirmed, reason: nil))
    let reader = TunnelAckReader { $0 == .current ? current : Data("1".utf8) }
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader, issueTicket: { _ in
        Issue.record("Staged recovery must not issue an enrollment ticket")
    })
    let next = UUID().uuidString
    let marker = try JSONEncoder().encode(owner)
    #expect(reader.savedPredecessor(configurationID: next, marker: marker, disconnected: false) == nil)
    let staged = try #require(reader.savedPredecessor(configurationID: next, marker: marker, disconnected: true))
    controller.observeCleanup(hasManager: true, configurationID: next,
                              active: false, disconnected: true, staged: staged, stopping: nil)
    #expect(controller.stopTarget == staged)
    #expect(controller.cleanup == .unknown)
    #expect(controller.cleanupBlocker == nil)
    #expect(throws: TunnelBarrierError.self) {
        try controller.recoverSavedPredecessor(expected: staged, staged: staged, stopping: nil, disconnected: false)
    }
    #expect(try controller.recoverSavedPredecessor(expected: staged, staged: staged, stopping: nil, disconnected: true))
    controller.observeCleanup(hasManager: true, configurationID: next,
                              active: false, disconnected: true, staged: staged, stopping: nil)
    #expect(controller.cleanup == .confirmed)

    controller.observeCleanup(hasManager: true, configurationID: next,
                              active: false, disconnected: true, staged: nil, stopping: nil)
    #expect(controller.cleanup == .unknown)
    #expect(controller.cleanupBlocker == .ownerUnverified)
}

@Test @MainActor func legacyManualStopDoesNotProveCleanup() throws {
    let reader = TunnelAckReader { _ in nil }
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader, issueTicket: { _ in
        Issue.record("Legacy Stop must not issue an enrollment ticket")
    })
    controller.observeCleanup(hasManager: true, configurationID: "legacy", active: true,
                              disconnected: false, staged: nil, stopping: nil)
    let target = try #require(controller.stopTarget)
    #expect(try target.requiresStop(current: controller.stopTarget, activeIdentity: controller.identity,
                                    alreadySent: nil, disconnecting: false))
    controller.observeCleanup(hasManager: true, configurationID: "legacy", active: false,
                              disconnected: true, staged: nil, stopping: target)
    #expect(controller.cleanup == .unknown)
    #expect(controller.cleanupBlocker == .legacyConfiguration)
    #expect(throws: TunnelBarrierError.self) {
        try controller.recoverSavedPredecessor(expected: target, staged: nil, stopping: target, disconnected: true)
    }
}

@Test(arguments: ["active", "stopping"])
@MainActor func recreatedControllerDoesNotTreatPreRebootRecordAsCleanup(state: String) throws {
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    // The v1 fixture deliberately has no boot field; a new GUI cannot infer cleanup from its age.
    var data: Data? = Data("""
    {"profile_id":"\(owner.profileID)","attempt_id":"\(owner.attemptID)",
    "instance_id":"\(owner.instanceID)","state":"\(state)"}
    """.utf8)
    let reader = TunnelAckReader { account in
        switch account {
        case .current: data
        case .enrolled: Data("1".utf8)
        case .initial: nil
        }
    }
    for _ in 0..<2 {
        let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader)
        for _ in 0..<2 {
            controller.observeCleanup(hasManager: true, configurationID: owner.profileID.uuidString,
                                      active: false, disconnected: true, staged: nil, stopping: nil)
            #expect(controller.cleanup == .pending)
            #expect(controller.stopTarget?.identity == owner)
        }
    }
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: reader)
    data = nil
    controller.observeCleanup(hasManager: true, configurationID: owner.profileID.uuidString,
                              active: false, disconnected: true, staged: nil, stopping: nil)
    #expect(controller.cleanup == .unknown)
    #expect(controller.cleanupBlocker == .ownerUnverified)
    data = try JSONEncoder().encode(TunnelAck(profile_id: owner.profileID, attempt_id: owner.attemptID,
                                              instance_id: owner.instanceID, state: .confirmed, reason: nil))
    controller.observeCleanup(hasManager: true, configurationID: owner.profileID.uuidString,
                              active: true, disconnected: false, staged: nil, stopping: nil)
    #expect(controller.cleanup != .confirmed)
    controller.observeCleanup(hasManager: true, configurationID: owner.profileID.uuidString,
                              active: false, disconnected: true, staged: nil, stopping: nil)
    #expect(controller.cleanup == .confirmed)
}
