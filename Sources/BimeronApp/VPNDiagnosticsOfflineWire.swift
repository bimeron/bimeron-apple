import Foundation

/// C05's offline fixture protocol. The production provider exposes no job capability.
@MainActor final class VPNDiagnosticsOfflineWire {
    typealias Exchange = (Data) async throws -> Data?

    private struct Reply<Result: Decodable>: Decodable {
        let version: Int
        let result: Result?
        let error: String?
    }

    private struct Request: Encodable {
        let version = 1
        let command: String
        var instance, session: String?
        var attempt: Int?
        var job_id, mode: String?
    }

    private struct Job: Decodable, Equatable {
        let instance, session, job_id, mode, phase: String
        let attempt, completed: Int
        let https, dns, icmp: String?
        let icmp_ms: Int?
        var binding: VPNCheck.Binding { .init(instance: instance, session: session, attempt: attempt) }
    }

    private let exchange: Exchange
    private var generations: [String: UInt64] = [:]
    private var last: (job: Job, check: VPNCheck, report: VPNReport)?

    private init(exchange: @escaping Exchange) { self.exchange = exchange }

    /// The caller must supply a provider exchange bound to an isolated C05 fixture.
    /// A shipping provider must leave this flag disabled.
    static func providerSession(enableOfflineFixtureJobs: Bool = false,
                                exchange: @escaping Exchange) async throws -> VPNDiagnosticsSession? {
        guard enableOfflineFixtureJobs else { return nil }
        return try await fixtureSession(exchange: exchange)
    }

    private static func fixtureSession(exchange: @escaping Exchange) async throws -> VPNDiagnosticsSession {
        let wire = VPNDiagnosticsOfflineWire(exchange: exchange)
        let (binding, _) = try await wire.current()
        let model = VPNDiagnostics(binding: binding, client: .init(supportedChecks: [.quick], snapshot: { expected in
            let (current, jobID) = try await wire.current()
            guard current == expected else { throw CocoaError(.coderReadCorrupt) }
            guard let id = jobID else { return nil }
            return try await wire.job("result", binding: expected, id: id).check
        }, report: { stamp in
            guard let report = wire.last?.report, report.stamp == stamp else { throw CocoaError(.coderReadCorrupt) }
            return report
        }, start: { expected, _, displayedID in
            let (current, currentID) = try await wire.current()
            guard current == expected else { throw CocoaError(.coderReadCorrupt) }
            guard currentID == displayedID else { throw VPNDiagnosticsStartError.jobChanged }
            return try await wire.job("start", binding: expected, id: nil).check.stamp.id
        }, stop: { stamp in
            let (current, jobID) = try await wire.current()
            guard current == stamp.binding, jobID == stamp.id, wire.last?.check.stamp == stamp else {
                throw CocoaError(.coderReadCorrupt)
            }
            _ = try await wire.job("cancel", binding: stamp.binding, id: stamp.id)
        }))
        return VPNDiagnosticsSession(model: model, recovery: nil, openSettings: nil)
    }

    private func current() async throws -> (VPNCheck.Binding, String?) {
        let snapshot: VPNDiagnosticsSnapshot.Observation = try await send(.init(command: "snapshot"))
        guard let binding = snapshot.connectedBinding else { throw CocoaError(.coderReadCorrupt) }
        return (binding, snapshot.job_id)
    }

    private func send<Result>(_ request: Request) async throws -> Result where Result: Decodable {
        let bytes = try JSONEncoder().encode(request)
        guard bytes.count <= 4096, let data = try await exchange(bytes) else {
            throw CocoaError(.xpcConnectionInterrupted)
        }
        try Task.checkCancellation()
        let reply = try JSONDecoder().decode(Reply<Result>.self, from: data)
        guard reply.version == 1, reply.error == nil, let result = reply.result else {
            throw CocoaError(.coderReadCorrupt)
        }
        return result
    }

    private func job(_ command: String, binding: VPNCheck.Binding, id: String?) async throws
        -> (check: VPNCheck, report: VPNReport) {
        let result: Job = try await send(.init(command: command, instance: binding.instance,
                                               session: binding.session, attempt: binding.attempt,
                                               job_id: id, mode: command == "start" ? "offline" : nil))
        guard result.binding == binding, result.mode == "offline",
              id == nil || result.job_id == id,
              result.job_id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil,
              (0...3).contains(result.completed),
              [result.https, result.dns, result.icmp].compactMap({ $0 }).count == result.completed,
              result.https.map({ ["204", "redirect", "timeout", "unexpected", "error"].contains($0) }) ?? true,
              result.dns.map({ ["address", "nxdomain", "nodata", "timeout", "error", "skipped"].contains($0) }) ?? true,
              result.icmp == nil || result.icmp == "unavailable", result.icmp_ms == nil else {
            throw CocoaError(.coderReadCorrupt)
        }

        let phase: VPNCheck.Phase
        switch result.phase {
        case "running" where result.completed < 3: phase = .running
        case "complete" where result.completed == 3: phase = .completed
        case "cancelled": phase = .stopped
        case "expired": phase = .interrupted
        default: throw CocoaError(.coderReadCorrupt)
        }

        let generation = generations[result.job_id] ?? UInt64(generations.count + 1)
        if let last {
            guard generation >= last.check.stamp.generation else { throw CocoaError(.coderReadCorrupt) }
            if generation == last.check.stamp.generation {
                guard result.completed >= last.job.completed,
                      last.job.phase == "running" || last.job == result,
                      last.job.https == nil || last.job.https == result.https,
                      last.job.dns == nil || last.job.dns == result.dns,
                      last.job.icmp == nil || last.job.icmp == result.icmp else {
                    throw CocoaError(.coderReadCorrupt)
                }
            }
        }

        let cursor = UInt64(result.completed)
        // The atomic fixture reply has no wire cursor or revision. Order only checked observations.
        let stamp = VPNCheck.Stamp(version: 1, binding: binding, id: result.job_id, generation: generation,
                                   revision: cursor * 2 + (phase.active ? 0 : 1), cursor: cursor)
        let dns: VPNCheck.DNS? = switch result.dns {
        case "address": .addressReturned
        case "nodata": .noAddress
        case "nxdomain": .nxdomain
        case "timeout": .timeout
        case "error": .error
        case "skipped": .skipped
        default: nil
        }
        let check = VPNCheck(stamp: stamp, kind: .quick, phase: phase,
                             progress: Double(result.completed) / 3, outcomes: dns.map { [$0] } ?? [])
        let lines = ["job_id: \(result.job_id)", "phase: \(result.phase)", "completed: \(result.completed)/3"]
            + [("HTTPS", result.https), ("DNS", result.dns), ("ICMP", result.icmp)].compactMap { key, value in
                value.map { "\(key): \($0)" }
            }
        let report = VPNReport(stamp: stamp, text: lines.joined(separator: "\n"))
        generations[result.job_id] = generation
        last = (result, check, report)
        return (check, report)
    }
}
