import BimeronStatistics
import Foundation

/// Uses the diagnostics v1 channel. A snapshot or an offline check alone cannot advertise ICMP.
@MainActor final class ProviderLatencyWire {
    struct VerifiedEndpoint: Equatable {
        let session: VPNCheck.Binding
        let endpoint: String
        // The v1 start reply can reuse a running job. Only an exclusive writer can
        // attribute a job newly observed after start to this caller.
        var exclusiveJobWriter = false
        var owner: VPNDiagnosticsProviderTransport.Capability?
        var icmpSupported = false
    }

    private struct Reply<Result: Decodable>: Decodable {
        let version: Int
        let result: Result?
        let error: String?
    }

    private struct Job: Decodable {
        let instance, session, mode, job_id, phase: String
        let attempt, completed: Int
        let icmp, https, dns: String?
        let icmp_ms, http_status: Int?
    }

    private let verifiedEndpoint: () -> VerifiedEndpoint?
    private let exchange: VPNDiagnosticsProviderTransport.Exchange
    private let now: () -> ContinuousClock.Instant
    private var inFlight = false

    init(verifiedEndpoint: @escaping () -> VerifiedEndpoint?,
         now: @escaping () -> ContinuousClock.Instant = { .now },
         exchange: @escaping VPNDiagnosticsProviderTransport.Exchange) {
        self.verifiedEndpoint = verifiedEndpoint
        self.exchange = exchange
        self.now = now
    }

    func capability(for statistics: ConnectionStatistics?) -> StatisticsLatencyCapability? {
        guard let endpoint = verifiedEndpoint(), endpoint.icmpSupported, endpoint.exclusiveJobWriter,
              let owner = endpoint.owner, owner.binding == endpoint.session,
              endpoint.session.valid, !endpoint.endpoint.isEmpty,
              let token = statistics?.token, statistics?.latest != nil, statistics?.status == .connected, statistics?.needsResync == false,
              token.identity == .init(instance: endpoint.session.instance,
                                      session: "\(endpoint.session.attempt):\(endpoint.session.session)") else { return nil }

        let binding = EndpointLatency.Binding(token: token, endpoint: endpoint.endpoint)
        return StatisticsLatencyCapability(binding: binding, probe: { [self] request in
            guard request.binding == binding else { return nil }
            return try? await measure(endpoint)
        })
    }

    private func measure(_ endpoint: VerifiedEndpoint) async throws -> Duration? {
        guard !inFlight, endpoint.icmpSupported, endpoint.exclusiveJobWriter else { return nil }
        inFlight = true
        defer { inFlight = false }

        let previous = try await snapshot(endpoint)
        let deadline = now() + .seconds(5)
        var job = try await requestJob(.startPing, endpoint, id: nil)
        let jobID = job.job_id
        // A reused job belongs to the previously observed request.
        guard previous.job_id != jobID else { return nil }

        do {
            try Task.checkCancellation()
            while job.phase == "running" {
                guard job.completed == 0, job.icmp == nil, job.icmp_ms == nil,
                      now() < deadline else { break }
                try await Task.sleep(for: .milliseconds(200))
                guard now() < deadline else { break }
                job = try await requestJob(.result(jobID), endpoint, id: jobID)
            }
        } catch {
            if job.phase == "running" { await cancelOwnedJob(endpoint, id: jobID) }
            throw error
        }

        if job.phase == "running" {
            await cancelOwnedJob(endpoint, id: jobID)
            return nil
        }
        guard job.phase == "complete", job.completed == 1, job.icmp == "measured",
              let milliseconds = job.icmp_ms, (0..<5_000).contains(milliseconds),
              now() < deadline, try await snapshot(endpoint).job_id == jobID,
              now() < deadline else { return nil }
        return .milliseconds(milliseconds)
    }

    private func cancelOwnedJob(_ endpoint: VerifiedEndpoint, id: String) async {
        // Cleanup must survive cancellation of the polling task. Core rechecks both binding and job ID.
        let cleanup = Task { @MainActor in
            _ = try? await requestJob(.cancel(id), endpoint, id: id)
        }
        await cleanup.value
    }

    private func snapshot(_ endpoint: VerifiedEndpoint) async throws -> VPNDiagnosticsSnapshot.Observation {
        let observation: VPNDiagnosticsSnapshot.Observation = try await send(.snapshot, endpoint)
        guard observation.connectedBinding == endpoint.session else { throw CocoaError(.coderReadCorrupt) }
        return observation
    }

    private func requestJob(_ command: VPNDiagnosticsProviderTransport.JobCommand, _ endpoint: VerifiedEndpoint,
                            id: String?) async throws -> Job {
        let binding = endpoint.session
        let job: Job = try await send(command, endpoint)
        guard job.instance == binding.instance, job.session == binding.session, job.attempt == binding.attempt,
              job.mode == "icmp", id == nil || job.job_id == id,
              job.job_id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil,
              job.https == nil, job.dns == nil, job.http_status == nil else {
            throw CocoaError(.coderReadCorrupt)
        }
        return job
    }

    private func send<Result: Decodable>(_ command: VPNDiagnosticsProviderTransport.JobCommand,
                                         _ endpoint: VerifiedEndpoint) async throws -> Result {
        guard let owner = endpoint.owner, owner.binding == endpoint.session,
              endpoint.icmpSupported, endpoint.exclusiveJobWriter,
              let guarded = VPNDiagnosticsProviderTransport.exchange(
                enableProviderJobs: true, capability: owner, pingOnly: true,
                currentCapability: { self.verifiedEndpoint()?.owner },
                ownsConnection: { self.verifiedEndpoint() == endpoint },
                sendProviderMessage: exchange
              ), let data = try await guarded(owner.request(command)) else {
            throw CocoaError(.xpcConnectionInterrupted)
        }
        let reply = try JSONDecoder().decode(Reply<Result>.self, from: data)
        guard reply.version == 1, reply.error == nil, let result = reply.result else {
            throw CocoaError(.coderReadCorrupt)
        }
        return result
    }
}
