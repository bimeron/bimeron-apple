import Foundation

struct TunnelIdentity: Codable, Equatable, Sendable {
    let profileID: UUID
    let attemptID: UUID
    let instanceID: UUID
}

struct TunnelStopTarget: Equatable, Sendable {
    let configurationID: String
    let identity: TunnelIdentity?

    func requiresStop(current: Self?, activeIdentity: TunnelIdentity?, alreadySent: Self?,
                      disconnecting: Bool) throws -> Bool {
        guard self == current else { throw TunnelBarrierError.unconfirmed }
        if alreadySent == self || disconnecting { return false }
        guard identity == activeIdentity else { throw TunnelBarrierError.unconfirmed }
        return true
    }
}

enum PacketTunnelCleanup: Equatable {
    case pending, failed(String), confirmed, unknown
}

struct TunnelAck: Codable {
    enum State: String, Codable { case active, stopping, failed, confirmed }
    let profile_id: UUID
    let attempt_id: UUID
    let instance_id: UUID
    let state: State
    let reason: String?

    var identity: TunnelIdentity {
        TunnelIdentity(profileID: profile_id, attemptID: attempt_id, instanceID: instance_id)
    }
}

enum TunnelCleanupBlocker: Equatable {
    case legacyConfiguration, ownerUnverified

    var reasonKey: String {
        switch self {
        case .legacyConfiguration:
            "VPN cleanup is blocked because the legacy configuration has no verifiable owner."
        case .ownerUnverified:
            "VPN cleanup is blocked because the original session owner could not be verified."
        }
    }
}

struct TunnelAckReader {
    enum Account: String { case current, enrolled, initial }
    let read: (Account) throws -> Data?
    private let resetInitial: (String) throws -> Void
    private let resetAll: () throws -> Void

    init(read: @escaping (Account) throws -> Data?,
         resetInitial: @escaping (String) throws -> Void = TunnelAckReader.deleteInitial,
         resetAll: @escaping () throws -> Void = TunnelAckReader.deleteAll) {
        self.read = read
        self.resetInitial = resetInitial
        self.resetAll = resetAll
    }

    private func verifiedData() throws -> Data? {
        let data = try read(.current)
        let enrolled = try read(.enrolled)
        guard data == nil ? enrolled == nil : enrolled == Data("1".utf8) else {
            throw TunnelBarrierError.unconfirmed
        }
        return data
    }

    func current() throws -> TunnelAck? {
        try verifiedData().map { try JSONDecoder().decode(TunnelAck.self, from: $0) }
    }

    func hasUnadmittedInitial(configurationID: String?) -> Bool {
        guard configurationID != nil else { return false }
        do {
            return try read(.current) == nil && read(.enrolled) == nil
                && read(.initial).map({ UUID(uuidString: String(decoding: $0, as: UTF8.self)) != nil }) == true
        } catch { return false }
    }

    func resetUnadmittedInitial(configurationID: String?) throws {
        guard let configurationID, hasUnadmittedInitial(configurationID: configurationID) else {
            throw TunnelBarrierError.unconfirmed
        }
        try resetInitial(configurationID)
    }

    func hasStaleRecordWithoutManager() -> Bool {
        do {
            return try read(.current) != nil || read(.enrolled) != nil || read(.initial) != nil
        } catch { return false }
    }

    func hasUnadmittedConfiguration() throws -> Bool {
        try read(.current) == nil && read(.enrolled) == nil
    }

    func resetStaleRecordWithoutManager() throws {
        guard hasStaleRecordWithoutManager() else { throw TunnelBarrierError.unconfirmed }
        try resetAll()
    }

    func ownership(hasManager: Bool, configurationID: String?) -> (record: TunnelAck?, blocker: TunnelCleanupBlocker?) {
        if hasManager, configurationID.flatMap(UUID.init(uuidString:)) == nil {
            return (nil, .legacyConfiguration)
        }
        do {
            let record = try current()
            if !hasManager, record == nil { return (nil, nil) }
            if hasManager, let record, record.profile_id.uuidString == configurationID {
                return (record, nil)
            }
        } catch {
            // Missing, inconsistent and unavailable records cannot establish ownership.
        }
        return (nil, .ownerUnverified)
    }

    func acceptsStatus(for expected: TunnelIdentity, configurationID: String?, connected: Bool) -> Bool {
        guard connected, configurationID == expected.profileID.uuidString,
              let ack = try? current() else { return false }
        return ack.identity == expected && ack.state == .active
    }

    func cleanup(for expected: TunnelIdentity?, disconnected: Bool) -> PacketTunnelCleanup {
        guard let expected, let ack = try? current(), ack.identity == expected else { return .unknown }
        switch ack.state {
        case .active, .stopping: return .pending
        case .failed:
            // Provider reasons are protocol codes. Never forward arbitrary text to presentation.
            switch ack.reason {
            case "timeout": return .failed("timeout")
            case "terminal": return .failed("terminal")
            case "unknown_handle": return .failed("unknown_handle")
            default: return .failed("cleanup_failed")
            }
        case .confirmed: return ack.reason == nil ? (disconnected ? .confirmed : .pending) : .unknown
        }
    }

    func savedPredecessor(configurationID: String?, marker: Data?, disconnected: Bool) -> TunnelStopTarget? {
        guard disconnected, let configurationID, UUID(uuidString: configurationID) != nil,
              let marker, let expected = try? JSONDecoder().decode(TunnelIdentity.self, from: marker),
              configurationID != expected.profileID.uuidString,
              cleanup(for: expected, disconnected: true) == .confirmed else { return nil }
        return TunnelStopTarget(configurationID: configurationID, identity: expected)
    }

    func cleanupRequest(for target: TunnelStopTarget, disconnected: Bool) throws -> Data {
        guard disconnected, let expected = target.identity, expected.profileID.uuidString == target.configurationID,
              let ack = try current(), ack.identity == expected,
              ack.state == .active || ack.state == .stopping || (ack.state == .failed && ack.reason == "timeout") else {
            throw TunnelBarrierError.unconfirmed
        }
        return try JSONEncoder().encode(["cleanup_only": ack])
    }

    // Forward exactly the verified provider record. The provider checks it again before creating Core.
    func options(for expected: TunnelIdentity?, initial: Bool) throws -> [String: NSObject] {
        let data = try verifiedData()
        if initial, expected == nil, data == nil { return ["stop_initial": NSNumber(value: true)] }
        guard !initial, let expected, let data,
              let ack = try? JSONDecoder().decode(TunnelAck.self, from: data),
              ack.identity == expected, ack.state == .confirmed, ack.reason == nil else { throw TunnelBarrierError.unconfirmed }
        return ["stop_predecessor": data as NSData]
    }
}

enum TunnelBarrierError: Error { case unconfirmed }

struct TunnelDeadline {
    let end: ContinuousClock.Instant?

    func check(at now: ContinuousClock.Instant = .now) throws {
        try Task.checkCancellation()
        if let end, now >= end { throw TunnelBarrierError.unconfirmed }
    }
}

@MainActor
func waitForTunnelCleanup(deadline: TunnelDeadline,
                          now: () -> ContinuousClock.Instant = { .now },
                          observe: () async throws -> PacketTunnelCleanup,
                          pause: () async throws -> Void) async throws {
    while true {
        try deadline.check(at: now())
        let result = try await observe()
        try deadline.check(at: now())
        switch result {
        case .confirmed: return
        case .pending: try await pause()
        case .failed, .unknown: throw TunnelBarrierError.unconfirmed
        }
    }
}

// A timed-out NE request may still complete. Keep its effects fenced until it returns.
@MainActor final class TunnelCommand {
    private var worker: Task<Void, Error>?
    private var target: TunnelStopTarget?
    private var generation = 0

    private func clear(_ generation: Int) {
        guard self.generation == generation else { return }
        worker = nil
        target = nil
    }
    var pending: Bool { worker != nil }

    func run(until deadline: ContinuousClock.Instant, joining stop: TunnelStopTarget? = nil,
             readOnly: Bool = false,
             operation: @escaping @MainActor () async throws -> Void) async throws {
        let limit = TunnelDeadline(end: deadline)
        try limit.check()
        let owns = worker == nil
        if owns {
            generation += 1
            let current = generation
            target = stop
            worker = Task {
                defer { self.clear(current) }
                try limit.check()
                try await operation()
                try limit.check()
            }
        }
        guard let task = worker, owns || (stop != nil && stop == target) else {
            throw TunnelBarrierError.unconfirmed
        }
        let current = generation
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                var waiting = true
                let timer = Task { @MainActor in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard waiting else { return }
                    waiting = false
                    if owns {
                        task.cancel()
                        // Stop has no asynchronous write. Cancellation fences any Stop
                        // after the read, and the controller remembers a Stop already sent.
                        if readOnly || stop != nil { self.clear(current) }
                    }
                    reply.resume(throwing: TunnelBarrierError.unconfirmed)
                }
                Task { @MainActor in
                    let result = await task.result
                    guard waiting else { return }
                    waiting = false
                    timer.cancel()
                    reply.resume(with: result)
                }
            }
        } onCancel: {
            if owns { task.cancel() }
        }
        try limit.check()
    }
}
