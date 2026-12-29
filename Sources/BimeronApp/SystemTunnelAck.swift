import Foundation
import Security

// A capability kept in the user's data protection Keychain scopes each provider record.
final class SystemTunnelAck {
    private var data: Data?
    private var initial: String?
    private var valid = true

    // Cold provider IPC may exceed polling's budget. Start reserves time for save/load and dispatch.
    @MainActor static func readReply(startDeadline: TunnelDeadline? = nil,
                          now: () -> ContinuousClock.Instant = { .now },
                          request: (ContinuousClock.Instant) async throws -> Data?) async throws -> Data? {
        let end = startDeadline?.end.map { $0 - .seconds(3) } ?? now() + .seconds(3)
        let limit = TunnelDeadline(end: end)
        try limit.check(at: now())
        let reply = try await request(end)
        try limit.check(at: now())
        return reply
    }

    func credential(for id: String, create: Bool = false) throws -> (token: Data, pending: Bool) {
        guard UUID(uuidString: id) != nil else { throw TunnelBarrierError.unconfirmed }
        let key = "system-ack-" + id
        if create {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw TunnelBarrierError.unconfirmed
            }
            try PacketTunnelProfileStore.write(key, Data([1]) + Data(bytes))
        }
        let token = try PacketTunnelProfileStore.read(key)
        if token.count == 33, token.first == 1 { return (Data(token.dropFirst()), true) }
        guard token.count == 32 else { throw TunnelBarrierError.unconfirmed }
        return (token, false)
    }

    func invalidate() {
        valid = false
        data = nil
        initial = nil
    }

    func accept(_ reply: Data?, id: String?, pending: Bool = false) throws {
        invalidate()
        if let id {
            guard let reply, reply.count <= 1024 else { throw TunnelBarrierError.unconfirmed }
            if reply.isEmpty {
                guard pending else { throw TunnelBarrierError.unconfirmed }
                initial = id
            } else {
                let ack = try JSONDecoder().decode(TunnelAck.self, from: reply)
                guard ack.profile_id.uuidString == id else { throw TunnelBarrierError.unconfirmed }
                data = reply
            }
        }
        valid = true
    }

    func reader() -> TunnelAckReader {
        TunnelAckReader(read: { account in
            guard self.valid else { throw TunnelBarrierError.unconfirmed }
            switch account {
            case .current: return self.data
            case .enrolled: return self.data == nil ? nil : Data("1".utf8)
            case .initial: return self.initial.map { Data($0.utf8) }
            }
        }, resetInitial: { _ in self.initial = nil }, resetAll: { self.invalidate() })
    }
}
