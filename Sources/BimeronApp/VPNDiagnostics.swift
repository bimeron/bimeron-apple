import Foundation
import Observation

struct VPNCheck {
    enum Kind: String, CaseIterable {
        case ping = "Diagnostic ping (not ICMP)"
        case quick = "Quick check"
        case local = "Local VPN status check"
        case series = "Five-minute DNS check"
    }
    enum Phase: String {
        case queued, running, stopping, stopped, interrupted, completed
        var active: Bool { [.queued, .running, .stopping].contains(self) }
    }
    enum DNS: String {
        case addressReturned = "Address returned"
        case ipv4 = "IPv4", nxdomain = "NXDOMAIN", noAddress = "No address"
        case timeout = "Timeout", error = "Error", skipped = "Skipped"
    }
    struct Binding: Equatable {
        let instance, session: String
        let attempt: Int

        var valid: Bool { !instance.isEmpty && !session.isEmpty && attempt >= 0 }
    }

    struct Stamp: Equatable {
        let version: Int
        let binding: Binding
        let id: String
        // Core assigns increasing generations across jobs in the same binding.
        let generation, revision, cursor: UInt64
    }
    let stamp: Stamp
    let kind: Kind
    let phase: Phase
    let progress: Double?
    let outcomes: [DNS]
}

struct VPNReport {
    let stamp: VPNCheck.Stamp
    let text: String
}

enum VPNDiagnosticsStartError: Error {
    case jobChanged
}

@MainActor struct VPNDiagnosticsClient {
    let supportedChecks: Set<VPNCheck.Kind>
    // Return nil only for verified idle in the requested session. Throw on telemetry loss.
    let snapshot: (VPNCheck.Binding) async throws -> VPNCheck?
    let report: (VPNCheck.Stamp) async throws -> VPNReport
    // Core must atomically reject competing starts and stale stop targets.
    let start: (VPNCheck.Binding, VPNCheck.Kind, String?) async throws -> String
    let stop: ((VPNCheck.Stamp) async throws -> Void)?
}

@MainActor @Observable final class VPNDiagnostics {
    private let client: VPNDiagnosticsClient
    private let binding: VPNCheck.Binding
    private(set) var job: VPNCheck?
    private(set) var text = ""
    private(set) var busy = false
    private(set) var available = false
    private(set) var problem: String?
    private var latest: VPNCheck?
    private var retiredGeneration: UInt64?
    private var expectedID: String?
    private var stoppingID: String?

    init(binding: VPNCheck.Binding, client: VPNDiagnosticsClient) {
        self.binding = binding
        self.client = client
    }

    var supportedChecks: [VPNCheck.Kind] {
        VPNCheck.Kind.allCases.filter { client.supportedChecks.contains($0) }
    }

    var canStart: Bool {
        !supportedChecks.isEmpty && available && !busy && job?.phase.active != true
    }
    var supportsStop: Bool { client.stop != nil }

    var canStop: Bool {
        supportsStop && available && !busy && stoppingID == nil && (job?.phase == .running || job?.phase == .queued)
    }

    func refresh() async {
        guard !busy, binding.valid else { return }
        busy = true
        defer { busy = false }
        if !available { expectedID = nil }
        await read()
    }

    func start(_ kind: VPNCheck.Kind) async {
        guard !Task.isCancelled, canStart, client.supportedChecks.contains(kind) else { return }
        busy = true
        defer { busy = false }
        do {
            let id = try await client.start(binding, kind, job?.stamp.id)
            try Task.checkCancellation()
            expectedID = id
            job = nil
            await read()
        } catch VPNDiagnosticsStartError.jobChanged {
            if !Task.isCancelled { await read() }
        } catch {
            if !Task.isCancelled { unavailable() }
        }
    }

    func stop() async {
        guard canStop, let job, let stop = client.stop else { return }
        busy = true
        defer { busy = false }
        do {
            try await stop(job.stamp)
            stoppingID = job.stamp.id
            await read()
        } catch { unavailable() }
    }

    private func read() async {
        for _ in 0..<2 {
            do {
                let snapshot = try await client.snapshot(binding)
                try Task.checkCancellation()
                guard let next = snapshot else {
                    guard expectedID == nil, job?.phase.active != true else { continue }
                    retiredGeneration = latest?.stamp.generation
                    job = nil
                    stoppingID = nil
                    available = true
                    problem = nil
                    return
                }
                let stamp = next.stamp
                guard stamp.version == 1, stamp.binding == binding, !stamp.id.isEmpty,
                      expectedID == nil || expectedID == stamp.id,
                      retiredGeneration.map({ stamp.generation > $0 }) ?? true else { continue }
                if let previous = latest {
                    let old = previous.stamp
                    if stamp.id == old.id {
                        guard stamp.generation == old.generation,
                              stamp.revision >= old.revision, stamp.cursor >= old.cursor,
                              next.kind == previous.kind,
                              previous.phase.active || previous.phase == next.phase,
                              previous.phase != .stopping || !next.phase.active || next.phase == .stopping else { continue }
                    } else {
                        guard stamp.generation > old.generation else { continue }
                    }
                }
                if stoppingID == stamp.id && [.queued, .running].contains(next.phase) { continue }
                latest = next
                let report = try await client.report(stamp)
                try Task.checkCancellation()
                guard report.stamp == stamp else { continue }
                if stoppingID != stamp.id || !next.phase.active { stoppingID = nil }
                job = next
                text = report.text
                expectedID = nil
                available = true
                problem = nil
                return
            } catch is CancellationError { break }
            catch { continue }
        }
        unavailable()
    }

    private func unavailable() {
        available = false
        problem = "Check interrupted or unavailable. Showing the last verified report."
    }

    func export(_ write: (String) throws -> Void) -> Bool {
        guard !text.isEmpty else { return false }
        do { try write(text); return true }
        catch { return false }
    }
}

@MainActor @Observable final class VPNRecovery {
    struct Target: Equatable {
        let owner, attempt: String
    }
    enum Status: Equatable {
        case permitted(Target), cleared(Target), unavailable
    }
    // Only the adapter can prove local ownership and exclusive cleanup permission.
    private let current: () async throws -> Status
    private let cleanup: (Target) async throws -> Void
    private(set) var pending: Target?
    private(set) var busy = false
    private(set) var message: String?

    init(current: @escaping () async throws -> Status, cleanup: @escaping (Target) async throws -> Void) {
        self.current = current
        self.cleanup = cleanup
    }

    func inspect() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        pending = nil
        message = nil
        guard case let .permitted(target) = try? await current(),
              !target.owner.isEmpty, !target.attempt.isEmpty else {
            message = "Recovery unavailable. Retry or open System Settings."
            return
        }
        pending = target
    }

    func cancel() { pending = nil }

    func confirm() async {
        guard !busy, let target = pending else { return }
        pending = nil
        busy = true
        defer { busy = false }
        do {
            guard try await current() == .permitted(target) else {
                message = "Tunnel status changed. Check again."
                return
            }
            try await cleanup(target)
            if try await current() == .cleared(target) {
                message = "Cleanup verified."
                return
            }
        } catch {}
        message = "Cleanup unconfirmed. Retry or open System Settings."
    }
}
