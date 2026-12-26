import Foundation

/// Authorization for job traffic on a real provider connection. The owner of that
/// connection must obtain the capability from a verified provider contract.
@MainActor enum VPNDiagnosticsProviderTransport {
    struct Capability: Equatable {
        let version: Int
        let binding: VPNCheck.Binding
        fileprivate let owner: Data

        fileprivate init(version: Int, binding: VPNCheck.Binding, owner: Data) {
            self.version = version
            self.binding = binding
            self.owner = owner
        }

        func request(_ command: JobCommand) throws -> Data {
            var fields: [String: Any] = [
                "version": version, "instance": binding.instance, "session": binding.session,
                "attempt": binding.attempt, "diagnostics_owner": owner.base64EncodedString()
            ]
            switch command {
            case .start:
                fields["command"] = "start"
                fields["mode"] = "local"
            case .startPing:
                fields["command"] = "start"
                fields["mode"] = "icmp"
            case .snapshot:
                fields["command"] = "snapshot"
            case .result(let id), .cancel(let id):
                fields["command"] = command.name
                fields["job_id"] = id
            }
            return try JSONSerialization.data(withJSONObject: fields)
        }
    }

    enum JobCommand {
        case start, startPing, snapshot, result(String), cancel(String)

        fileprivate var name: String {
            switch self {
            case .start: "start"
            case .startPing: "start"
            case .snapshot: "snapshot"
            case .result: "result"
            case .cancel: "cancel"
            }
        }
    }

    typealias Exchange = @MainActor (Data) async throws -> Data?

    private struct JobRequest: Decodable {
        let version: Int
        let command, instance, session: String
        let attempt: Int
        let job_id, mode: String?
        let diagnostics_owner: Data
    }

    /// The bytes must be the same owner value enrolled in trusted startup options.
    static func discover(enableProviderJobs: Bool = false, startupOwner: Data?,
                         ownsConnection: @MainActor () -> Bool, sendProviderMessage: Exchange) async throws -> Capability? {
        guard enableProviderJobs, let startupOwner, startupOwner.count == 32, ownsConnection() else { return nil }
        try Task.checkCancellation()
        let request = try JSONSerialization.data(withJSONObject: [
            "version": 1, "command": "snapshot", "diagnostics_owner": startupOwner.base64EncodedString()
        ])
        guard let reply = try await sendProviderMessage(request) else { return nil }
        try Task.checkCancellation()
        guard ownsConnection() else { return nil }
        let snapshot = try JSONDecoder().decode(VPNDiagnosticsSnapshot.self, from: reply)
        guard snapshot.version == 1, snapshot.error == nil, let result = snapshot.result,
              result.local_diagnostics == true, let binding = result.connectedBinding else { return nil }
        return Capability(version: snapshot.version, binding: binding, owner: startupOwner)
    }

    static func exchange(enableProviderJobs: Bool = false,
                         capability: Capability?,
                         pingOnly: Bool = false,
                         currentCapability: @escaping @MainActor () -> Capability?,
                         ownsConnection: @escaping @MainActor () -> Bool,
                         sendProviderMessage: @escaping Exchange) -> Exchange? {
        guard enableProviderJobs, let capability, capability.version == 1, capability.binding.valid else { return nil }

        func verify(allowCancelledReceipt: Bool = false) throws {
            if !allowCancelledReceipt { try Task.checkCancellation() }
            guard ownsConnection(), currentCapability() == capability else {
                throw CocoaError(.xpcConnectionInterrupted)
            }
        }

        return { data in
            try verify()
            guard data.count <= 4096,
                  let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(fields.keys).isSubset(of: ["version", "command", "instance", "session", "attempt", "job_id", "mode", "diagnostics_owner"]) else {
                throw CocoaError(.coderReadCorrupt)
            }
            let request = try JSONDecoder().decode(JobRequest.self, from: data)
            guard request.version == capability.version,
                  request.instance == capability.binding.instance, request.session == capability.binding.session,
                  request.attempt == capability.binding.attempt,
                  request.diagnostics_owner == capability.owner,
                  validJobCommand(request, pingOnly: pingOnly) else { throw CocoaError(.coderReadCorrupt) }
            let reply = try await sendProviderMessage(data)
            try verify(allowCancelledReceipt: pingOnly && request.command == "start")
            return reply
        }
    }

    private static func validJobCommand(_ request: JobRequest, pingOnly: Bool) -> Bool {
        switch request.command {
        case "start": request.mode == (pingOnly ? "icmp" : "local") && request.job_id == nil
        case "snapshot": pingOnly && request.mode == nil && request.job_id == nil
        case "result", "cancel": request.mode == nil && request.job_id.map { !$0.isEmpty } == true
        default: false
        }
    }
}
