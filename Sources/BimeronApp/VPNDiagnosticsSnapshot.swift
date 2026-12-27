import Foundation

struct VPNDiagnosticsSnapshot: Decodable {
    static let request = Data(#"{"version":1,"command":"snapshot"}"#.utf8)

    struct Status: Decodable {
        struct Session: Decodable {
            let id: String
            let active: Bool
            let mode: String
        }

        let State: String
        let Attempt: Int
        let Session: Session?
    }

    struct Observation: Decodable {
        struct Snapshot: Decodable {
            let status: Status
        }

        let instance, session: String
        let attempt: Int
        let event_drops: UInt64
        let job_id: String?
        let local_diagnostics: Bool?
        let snapshot: Snapshot

        var connectedBinding: VPNCheck.Binding? {
            let binding = VPNCheck.Binding(instance: instance, session: session, attempt: attempt)
            let status = snapshot.status
            guard binding.valid, status.State == "connected", status.Attempt == attempt,
                  let inner = status.Session, inner.id == session, inner.active, inner.mode == "vpn" else { return nil }
            return binding
        }
    }

    let version: Int
    let result: Observation?
    let error: String?

    static func report(from data: Data?, translate: (String) -> String) throws -> String {
        guard let data else { throw CocoaError(.xpcConnectionInterrupted) }
        let reply = try JSONDecoder().decode(Self.self, from: data)
        guard reply.version == 1, reply.error == nil, let observation = reply.result,
              observation.connectedBinding != nil else {
            throw CocoaError(.coderReadCorrupt)
        }

        return [
            translate("Core reports a connected VPN session."),
            translate("Network checks are unavailable."),
            "\(translate("Dropped Core events")): \(observation.event_drops)"
        ].joined(separator: "\n")
    }
}
