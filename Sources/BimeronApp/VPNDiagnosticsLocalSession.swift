import Foundation

/// Maps passive Core observations to the diagnostics panel without enabling network probes.
@MainActor final class VPNDiagnosticsLocalSession {
    private struct Reply: Decodable {
        let version: Int
        let result: Job?
        let error: String?
    }

    private struct Job: Decodable, Equatable {
        let instance, session, mode, job_id, phase: String
        let attempt, completed: Int
        let local, https, dns, icmp: String?
        let icmp_ms, http_status: Int?
    }

    private let capability: VPNDiagnosticsProviderTransport.Capability
    private let snapshot: () async throws -> VPNDiagnosticsSnapshot.Observation
    private let exchange: VPNDiagnosticsProviderTransport.Exchange
    private let translate: (String) -> String
    private var generations: [String: UInt64] = [:]
    private var latest: (job: Job, check: VPNCheck, report: VPNReport)?

    private init(capability: VPNDiagnosticsProviderTransport.Capability,
                 snapshot: @escaping () async throws -> VPNDiagnosticsSnapshot.Observation,
                 exchange: @escaping VPNDiagnosticsProviderTransport.Exchange,
                 translate: @escaping (String) -> String) {
        self.capability = capability
        self.snapshot = snapshot
        self.exchange = exchange
        self.translate = translate
    }

    static func make(capability: VPNDiagnosticsProviderTransport.Capability,
                     snapshot: @escaping () async throws -> VPNDiagnosticsSnapshot.Observation,
                     exchange: @escaping VPNDiagnosticsProviderTransport.Exchange,
                     translate: @escaping (String) -> String) -> VPNDiagnosticsSession {
        let wire = Self(capability: capability, snapshot: snapshot, exchange: exchange, translate: translate)
        let model = VPNDiagnostics(binding: capability.binding, client: .init(supportedChecks: [.local], snapshot: { _ in
            guard let id = try await wire.currentJobID() else { return nil }
            return try await wire.read(.result(id), expectedID: id)
        }, report: { stamp in
            guard let report = wire.latest?.report, report.stamp == stamp else { throw CocoaError(.coderReadCorrupt) }
            return report
        }, start: { _, _, displayedID in
            guard try await wire.currentJobID() == displayedID else { throw VPNDiagnosticsStartError.jobChanged }
            return try await wire.read(.start).stamp.id
        }, stop: { stamp in
            guard try await wire.currentJobID() == stamp.id, wire.latest?.check.stamp == stamp else {
                throw CocoaError(.coderReadCorrupt)
            }
            _ = try await wire.read(.cancel(stamp.id), expectedID: stamp.id)
        }))
        return VPNDiagnosticsSession(model: model, recovery: nil, openSettings: nil)
    }

    private func currentJobID() async throws -> String? {
        let observation = try await snapshot()
        guard observation.local_diagnostics == true, observation.connectedBinding == capability.binding else {
            throw CocoaError(.coderReadCorrupt)
        }
        return observation.job_id
    }

    private func read(_ command: VPNDiagnosticsProviderTransport.JobCommand, expectedID: String? = nil) async throws -> VPNCheck {
        guard let data = try await exchange(capability.request(command)) else { throw CocoaError(.xpcConnectionInterrupted) }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let binding = capability.binding
        guard reply.version == 1, reply.error == nil, let job = reply.result,
              job.mode == "local", job.instance == binding.instance, job.session == binding.session,
              job.attempt == binding.attempt, expectedID == nil || job.job_id == expectedID,
              job.job_id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil,
              job.dns == nil, job.https == nil, job.icmp == nil, job.icmp_ms == nil, job.http_status == nil,
              (job.completed == 0 && job.local == nil) || (job.completed == 1 && job.local == "connected")
        else { throw CocoaError(.coderReadCorrupt) }

        let phase: VPNCheck.Phase
        switch job.phase {
        case "running": phase = .running
        case "complete" where job.completed == 1: phase = .completed
        case "cancelled": phase = .stopped
        case "expired": phase = .interrupted
        default: throw CocoaError(.coderReadCorrupt)
        }
        let generation = generations[job.job_id] ?? UInt64(generations.count + 1)
        if let latest {
            guard generation >= latest.check.stamp.generation else { throw CocoaError(.coderReadCorrupt) }
            if generation == latest.check.stamp.generation {
                guard job.completed >= latest.job.completed, latest.job.phase == "running" || latest.job == job else {
                    throw CocoaError(.coderReadCorrupt)
                }
            }
        }
        let cursor = UInt64(job.completed)
        let stamp = VPNCheck.Stamp(version: 1, binding: binding, id: job.job_id, generation: generation,
                                   revision: cursor * 2 + (phase.active ? 0 : 1), cursor: cursor)
        let check = VPNCheck(stamp: stamp, kind: .local, phase: phase, progress: Double(job.completed), outcomes: [])
        let status = translate(phase.rawValue)
        let text = job.local == "connected" ? translate("VPN connected") : status.prefix(1).uppercased() + String(status.dropFirst())
        generations[job.job_id] = generation
        latest = (job, check, VPNReport(stamp: stamp, text: text))
        return check
    }
}
