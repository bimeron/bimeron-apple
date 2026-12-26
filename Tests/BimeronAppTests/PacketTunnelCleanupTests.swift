import BimeronDaemon
import Foundation
import Testing
@testable import BimeronApp

private let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())

private func record(_ state: String, _ id: TunnelIdentity = owner) -> Data {
    Data("""
    {"profile_id":"\(id.profileID)","attempt_id":"\(id.attemptID)","instance_id":"\(id.instanceID)","state":"\(state)"}
    """.utf8)
}

@Test func exactProviderAndDisconnectAreBothRequired() throws {
    var data: Data? = record("stopping")
    let reader = TunnelAckReader { $0 == .current ? data : Data("1".utf8) }
    #expect(reader.cleanup(for: owner, disconnected: true) == .pending)
    data = record("confirmed")
    #expect(reader.cleanup(for: owner, disconnected: false) == .pending)
    #expect(reader.cleanup(for: owner, disconnected: true) == .confirmed)
    #expect(reader.cleanup(for: nil, disconnected: true) == .unknown)
    let options = try reader.options(for: owner, initial: false)
    #expect(options["stop_predecessor"] as? Data == data)
    for stale in [
        TunnelIdentity(profileID: UUID(), attemptID: owner.attemptID, instanceID: owner.instanceID),
        TunnelIdentity(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID),
        TunnelIdentity(profileID: owner.profileID, attemptID: owner.attemptID, instanceID: UUID())
    ] {
        data = record("confirmed", stale)
        #expect(reader.cleanup(for: owner, disconnected: true) == .unknown)
        #expect(throws: (any Error).self) { try reader.options(for: owner, initial: false) }
    }
}

@Test func failedOrLostRecordCannotAuthorizeStart() {
    for data in [nil, Data(), record("invalid"), record("active"), record("failed"), record("stopping")] {
        let reader = TunnelAckReader { $0 == .current ? data : Data("1".utf8) }
        #expect(reader.cleanup(for: owner, disconnected: true) != .confirmed)
        #expect(throws: (any Error).self) { try reader.options(for: owner, initial: false) }
    }
    let unavailable = TunnelAckReader { _ in throw CocoaError(.fileReadUnknown) }
    #expect(unavailable.cleanup(for: owner, disconnected: true) == .unknown)
    #expect(throws: (any Error).self) { try unavailable.options(for: nil, initial: true) }
}

@Test @MainActor func deadlineIncludesQueueAndLastObservation() async throws {
    let end = ContinuousClock.now
    for offset in [-1, 0, 1] {
        var clock = end - .seconds(1)
        var reads = 0
        do {
            try await waitForTunnelCleanup(deadline: .init(end: end), now: { clock }, observe: {
                reads += 1
                if reads == 1 { return .pending }
                clock = end + .nanoseconds(offset)
                return .confirmed
            }, pause: {})
            #expect(offset < 0)
        } catch { #expect(offset >= 0) }
        #expect(reads == 2)
    }
    await #expect(throws: TunnelBarrierError.self) {
        try await waitForTunnelCleanup(deadline: .init(end: end), now: { end }, observe: {
            Issue.record("Expired request reached the provider")
            return .confirmed
        }, pause: {})
    }
}

@Test func enrollmentRequiresBothRecordsOrNeither() throws {
    let empty = TunnelAckReader { _ in nil }
    #expect(try empty.options(for: nil, initial: true)["stop_initial"] as? NSNumber == true)
    #expect(throws: (any Error).self) { try empty.options(for: nil, initial: false) }
    for (current, enrolled): (Data?, Data?) in [
        (nil, Data("1".utf8)), (record("confirmed"), nil), (record("confirmed"), Data("0".utf8))
    ] {
        let reader = TunnelAckReader { $0 == .current ? current : enrolled }
        #expect(throws: (any Error).self) { try reader.options(for: nil, initial: true) }
        #expect(throws: (any Error).self) { try reader.options(for: owner, initial: false) }
    }
}

@Test @MainActor func cancellationCannotResumeSwitchWithLateConfirmation() async {
    let task = Task { @MainActor in
        try await waitForTunnelCleanup(deadline: .init(end: .now + .seconds(15)), observe: {
            withUnsafeCurrentTask { $0?.cancel() }
            return .confirmed
        }, pause: {})
    }
    do {
        try await task.value
        Issue.record("Cancelled switch accepted a late record")
    } catch { #expect(error is CancellationError) }
}

@Test func cleanupOnlyIsBoundToOneOwnerAndCarriesNoProfileData() throws {
    let target = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    let reader = TunnelAckReader { $0 == .current ? record("stopping") : Data("1".utf8) }
    let request = try reader.cleanupRequest(for: target, disconnected: true)
    let fields = try JSONDecoder().decode([String: TunnelAck].self, from: request)
    #expect(fields.count == 1)
    #expect(fields["cleanup_only"]?.identity == owner)
    for mismatch in [
        TunnelStopTarget(configurationID: UUID().uuidString, identity: owner),
        TunnelStopTarget(configurationID: target.configurationID, identity: nil),
        TunnelStopTarget(configurationID: target.configurationID,
                         identity: TunnelIdentity(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID))
    ] {
        #expect(throws: (any Error).self) { try reader.cleanupRequest(for: mismatch, disconnected: true) }
    }
    let expired = TunnelAckReader { $0 == .current ? record("active") : Data("1".utf8) }
    #expect(throws: TunnelBarrierError.self) { try expired.cleanupRequest(for: target, disconnected: false) }
    let pending = try expired.cleanupRequest(for: target, disconnected: true)
    #expect(try JSONDecoder().decode([String: TunnelAck].self, from: pending)["cleanup_only"]?.state == .active)
    #expect(expired.cleanup(for: owner, disconnected: true) == .pending)
    for state in ["confirmed", "failed"] {
        let other = TunnelAckReader { $0 == .current ? record(state) : Data("1".utf8) }
        #expect(throws: (any Error).self) { try other.cleanupRequest(for: target, disconnected: true) }
    }
}

@Test func manualStopIsSentOnceAndNeverFollowsAReplacement() throws {
    let a = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    let other = TunnelIdentity(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID)
    let b = TunnelStopTarget(configurationID: a.configurationID, identity: other)
    #expect(try a.requiresStop(current: a, activeIdentity: owner, alreadySent: nil, disconnecting: false))
    #expect(try !a.requiresStop(current: a, activeIdentity: owner, alreadySent: a, disconnecting: false))
    #expect(try !a.requiresStop(current: a, activeIdentity: nil, alreadySent: nil, disconnecting: true))
    #expect(throws: TunnelBarrierError.self) {
        try a.requiresStop(current: b, activeIdentity: other, alreadySent: a, disconnecting: false)
    }
    let legacy = TunnelStopTarget(configurationID: a.configurationID, identity: nil)
    #expect(try legacy.requiresStop(current: legacy, activeIdentity: nil, alreadySent: nil, disconnecting: false))
    #expect(throws: TunnelBarrierError.self) {
        try legacy.requiresStop(current: a, activeIdentity: owner, alreadySent: nil, disconnecting: false)
    }
}

@Test func interruptedSaveRequiresUnchangedPredecessorAndDisconnectedManager() throws {
    let b = UUID().uuidString
    let marker = try JSONEncoder().encode(owner)
    var data = record("confirmed")
    let reader = TunnelAckReader { $0 == .current ? data : Data("1".utf8) }
    #expect(reader.savedPredecessor(configurationID: b, marker: marker, disconnected: true)
            == TunnelStopTarget(configurationID: b, identity: owner))
    #expect(reader.savedPredecessor(configurationID: b, marker: nil, disconnected: true) == nil)
    #expect(reader.savedPredecessor(configurationID: b, marker: marker, disconnected: false) == nil)
    data = record("confirmed", .init(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID))
    #expect(reader.savedPredecessor(configurationID: b, marker: marker, disconnected: true) == nil)
}

@Test @MainActor func quitJoinsStopAndCannotFollowAnotherOwner() async throws {
    let command = TunnelCommand()
    let a = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    let deadline = ContinuousClock.now + .seconds(2)
    var sends = 0
    var callback: CheckedContinuation<Void, Never>?
    let first = Task {
        try await command.run(until: deadline, joining: a) {
            sends += 1
            await withCheckedContinuation { callback = $0 }
        }
    }
    while callback == nil { await Task.yield() }
    do {
        try await command.run(until: deadline, joining: .init(configurationID: UUID().uuidString, identity: nil)) {
            sends += 1
        }
        Issue.record("Changed owner joined Stop")
    } catch { #expect(error is TunnelBarrierError) }
    Task { @MainActor in callback?.resume() }
    try await command.run(until: deadline, joining: a) { sends += 1 }
    try await first.value
    #expect(sends == 1)
}

@Test @MainActor func missingCallbackReleasesWaiterButFencesNewEffects() async throws {
    let command = TunnelCommand()
    var callback: CheckedContinuation<Void, Never>?
    var effects = 0
    do {
        try await command.run(until: .now + .milliseconds(500)) {
            await withCheckedContinuation { callback = $0 }
            try Task.checkCancellation()
            effects += 1
        }
        Issue.record("Missing callback reported success")
    } catch { #expect(error is TunnelBarrierError) }
    #expect(command.pending)
    do {
        try await command.run(until: .now + .seconds(1)) { effects += 1 }
        Issue.record("Concurrent command accepted")
    } catch { #expect(error is TunnelBarrierError) }
    callback?.resume()
    while command.pending { await Task.yield() }
    #expect(effects == 0)
}

@Test func lateStatusRequiresTheSameLiveAttempt() {
    var data = record("active")
    let reader = TunnelAckReader { $0 == .current ? data : Data("1".utf8) }
    let id = owner.profileID.uuidString
    #expect(reader.acceptsStatus(for: owner, configurationID: id, connected: true))
    #expect(!reader.acceptsStatus(for: owner, configurationID: id, connected: false))
    data = record("stopping")
    #expect(!reader.acceptsStatus(for: owner, configurationID: id, connected: true))
    data = record("active", .init(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID))
    #expect(!reader.acceptsStatus(for: owner, configurationID: id, connected: true))
}

@Test @MainActor func quitCanRetryWhenThePreviousReadNeverReturned() async throws {
    let command = TunnelCommand()
    let target = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    var firstReply: CheckedContinuation<Void, Never>?
    var stopCount = 0
    var readCount = 0

    do {
        try await command.run(until: .now + .milliseconds(50), joining: target) {
            readCount += 1
            await withCheckedContinuation { firstReply = $0 }
            try Task.checkCancellation()
            stopCount += 1
        }
        Issue.record("Quit succeeded without a reply")
    } catch { #expect(error is TunnelBarrierError) }

    #expect(firstReply != nil)
    #expect(!command.pending)
    try await command.run(until: .now + .seconds(2), joining: target) {
        readCount += 1
        stopCount += 1
    }
    firstReply?.resume()
    #expect(readCount == 2)
    #expect(stopCount == 1)
}

@Test func cleanupOwnershipDistinguishesLegacyMissingAndMismatchedRecords() throws {
    let foreign = TunnelIdentity(profileID: UUID(), attemptID: owner.attemptID, instanceID: owner.instanceID)
    let matchingID = owner.profileID.uuidString
    let clean = TunnelAckReader { _ in nil }
    #expect(clean.ownership(hasManager: false, configurationID: nil).blocker == nil)
    #expect(clean.ownership(hasManager: true, configurationID: nil).blocker == .legacyConfiguration)
    #expect(clean.ownership(hasManager: true, configurationID: "legacy").blocker == .legacyConfiguration)
    #expect(clean.ownership(hasManager: true, configurationID: matchingID).blocker == .ownerUnverified)

    for data in [record("confirmed", foreign), Data("404".utf8)] {
        let reader = TunnelAckReader { $0 == .current ? data : Data("1".utf8) }
        let observation = reader.ownership(hasManager: true, configurationID: matchingID)
        #expect(observation.record == nil)
        #expect(observation.blocker == .ownerUnverified)
        #expect(reader.cleanup(for: owner, disconnected: true) == .unknown)
        #expect(throws: (any Error).self) {
            try reader.cleanupRequest(for: .init(configurationID: matchingID, identity: owner), disconnected: true)
        }
    }

    let verified = TunnelAckReader { $0 == .current ? record("confirmed") : Data("1".utf8) }
    #expect(verified.ownership(hasManager: false, configurationID: nil).blocker == .ownerUnverified)
    #expect(verified.ownership(hasManager: true, configurationID: matchingID).record?.identity == owner)
    #expect(verified.cleanup(for: owner, disconnected: false) == .pending)
    #expect(verified.cleanup(for: owner, disconnected: true) == .confirmed)

    let partial = TunnelAckReader { $0 == .enrolled ? Data("1".utf8) : nil }
    let unavailable = TunnelAckReader { _ in throw CocoaError(.fileReadUnknown) }
    for reader in [partial, unavailable] {
        #expect(reader.ownership(hasManager: false, configurationID: nil).blocker == .ownerUnverified)
        #expect(throws: (any Error).self) { try reader.options(for: nil, initial: true) }
    }
}

@Test func unadmittedInitialResetRequiresDisconnectedUnenrolledState() throws {
    let id = UUID().uuidString
    var deleted: [String] = []
    let reader = TunnelAckReader(read: { account in
        account == .initial ? Data(id.utf8) : nil
    }, resetInitial: { deleted.append($0) })
    #expect(reader.hasUnadmittedInitial(configurationID: id))
    #expect(reader.hasUnadmittedInitial(configurationID: UUID().uuidString))
    try reader.resetUnadmittedInitial(configurationID: id)
    #expect(deleted == [id])

    for (current, enrolled): (Data?, Data?) in [(record("confirmed"), Data("1".utf8)), (nil, Data("1".utf8))] {
        let guarded = TunnelAckReader(read: { account in
            switch account {
            case .current: current
            case .enrolled: enrolled
            case .initial: Data(id.utf8)
            }
        }, resetInitial: { Issue.record("Guarded initial ticket must not be deleted: \($0)") })
        #expect(!guarded.hasUnadmittedInitial(configurationID: id))
        #expect(throws: TunnelBarrierError.self) { try guarded.resetUnadmittedInitial(configurationID: id) }
    }
}

@Test func unadmittedConfigurationRequiresAbsenceOfCurrentAndEnrollment() throws {
    let current = record("active")
    for (presentCurrent, presentEnrollment, expected) in [
        (false, false, true),
        (true, false, false),
        (false, true, false),
        (true, true, false),
    ] {
        let reader = TunnelAckReader { account in
            switch account {
            case .current: presentCurrent ? current : nil
            case .enrolled: presentEnrollment ? Data("1".utf8) : nil
            case .initial: nil
            }
        }
        #expect(try reader.hasUnadmittedConfiguration() == expected)
    }
}

@Test func staleRecordWithoutManagerCanBeReset() throws {
    var reset = false
    let reader = TunnelAckReader(read: { account in
        switch account {
        case .current: record("confirmed")
        case .enrolled: Data("1".utf8)
        case .initial: nil
        }
    }, resetAll: { reset = true })
    #expect(reader.hasStaleRecordWithoutManager())
    try reader.resetStaleRecordWithoutManager()
    #expect(reset)

    var activeReset = false
    let active = TunnelAckReader(read: { account in
        switch account {
        case .current: record("active")
        case .enrolled: Data("1".utf8)
        case .initial: nil
        }
    }, resetAll: { activeReset = true })
    #expect(active.hasStaleRecordWithoutManager())
    try active.resetStaleRecordWithoutManager()
    #expect(activeReset)
}

@Test @MainActor func cleanupBlockerExplainsOwnershipAndClearsAfterVerification() {
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Cleanup presentation must not call the daemon")
        throw CocoaError(.featureUnsupported)
    }), launch: { Issue.record("Cleanup presentation must not launch Core") })
    connection.observePacketCleanup(.unknown, state: .connecting, active: true, reachable: true, blocker: .ownerUnverified)
    #expect(connection.recoveryReasonKey == nil)
    for blocker in [TunnelCleanupBlocker.legacyConfiguration, .ownerUnverified] {
        connection.observePacketCleanup(.unknown, state: .stopped, active: false, reachable: true, blocker: blocker)
        #expect(connection.recoveryReasonKey == blocker.reasonKey)
        #expect(Localization.text(blocker.reasonKey, language: "en") == blocker.reasonKey)
        #expect(Localization.text(blocker.reasonKey, language: "ru") != blocker.reasonKey)
    }
    connection.observePacketCleanup(.confirmed, state: .stopped, active: false, reachable: true)
    #expect(connection.recoveryReasonKey == nil)
}
