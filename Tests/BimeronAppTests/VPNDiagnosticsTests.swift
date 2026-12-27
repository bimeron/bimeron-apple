import Foundation
import Testing
@testable import BimeronApp

@MainActor private final class CheckFixture {
    var phase: VPNCheck.Phase?
    var session = "one"
    var instance = "core"
    var attempt = 1
    var jobID = "job"
    var starts = 0
    var cancelDuringStart = false
    var reads = 0
    var stale = 0
    var offline = false
    var stopRefused = false
    var stops = 0
    var generation: UInt64 = 1
    var revision: UInt64 = 3

    func window(checks: Set<VPNCheck.Kind> = Set(VPNCheck.Kind.allCases), supportsStop: Bool = true) -> VPNDiagnostics {
        let stop: ((VPNCheck.Stamp) async throws -> Void)?
        if supportsStop {
            stop = { stamp in
                #expect(stamp.binding == .init(instance: "core", session: "one", attempt: 1))
                self.stops += 1
                if self.stopRefused { throw CocoaError(.fileWriteNoPermission) }
                self.phase = .stopped
                self.revision += 1
            }
        } else {
            stop = nil
        }
        return VPNDiagnostics(binding: .init(instance: "core", session: "one", attempt: 1), client: .init(supportedChecks: checks, snapshot: { _ in
            if self.offline { throw CancellationError() }
            return self.phase.map {
                VPNCheck(stamp: .init(version: 1, binding: .init(instance: self.instance, session: self.session, attempt: self.attempt), id: self.jobID, generation: self.generation, revision: self.revision, cursor: 9),
                         kind: .series, phase: $0, progress: 0.22, outcomes: [.timeout, .skipped])
            }
        }, report: { stamp in
            self.reads += 1
            if self.reads <= self.stale {
                return VPNReport(stamp: .init(version: 1, binding: .init(instance: "core", session: "one", attempt: 1), id: "job", generation: 1, revision: 3, cursor: 8), text: "wrong")
            }
            return VPNReport(stamp: stamp, text: "DNS — \(self.phase!.rawValue)\n")
        }, start: { _, _, _ in
            self.starts += 1
            if self.cancelDuringStart {
                await Task.yield()
                withUnsafeCurrentTask { $0?.cancel() }
            }
            self.phase = .queued
            return "job"
        }, stop: stop))
    }
}

@MainActor struct VPNDiagnosticsTests {
    @Test func backgroundStopAndExport() async {
        let core = CheckFixture()
        let first = core.window()
        await first.refresh()
        await first.start(.series)
        await first.start(.quick)
        #expect(core.starts == 1)
        core.phase = .running
        let reopened = core.window()
        await reopened.refresh()
        #expect(reopened.canStop)
        await reopened.stop()
        #expect(!reopened.export { _ in throw CocoaError(.fileWriteNoPermission) })
        var data = Data()
        #expect(reopened.export { data = Data($0.utf8) })
        #expect(data == Data("DNS — stopped\n".utf8))
    }

    @Test func capabilitiesFenceCommandsAndRefusedStopCanBeRetried() async {
        let core = CheckFixture()
        let model = core.window(checks: [.series])
        await model.refresh()
        #expect(model.supportedChecks == [.series])
        await model.start(.ping)
        #expect(core.starts == 0)
        await model.start(.series)
        #expect(core.starts == 1)

        let readOnly = core.window(checks: [], supportsStop: false)
        await readOnly.refresh()
        await readOnly.stop()
        #expect(!readOnly.canStart && !readOnly.canStop)
        #expect(core.stops == 0)

        core.stopRefused = true
        await model.stop()
        #expect(!model.available && !model.canStop)
        #expect(model.text == "DNS — queued\n")
        core.stopRefused = false
        await model.refresh()
        await model.stop()
        #expect(core.stops == 2 && model.job?.phase == .stopped)
        let export = VPNDiagnosticsExportState()
        var bytes = Data()
        export.save(model.text, chooseDestination: { nil }, write: { _, _ in
            Issue.record("Cancelled Save must not write")
        })
        export.save(model.text, chooseDestination: { URL(fileURLWithPath: "/fixture/report.txt") },
                    write: { text, _ in bytes = Data(text.utf8) })
        #expect(bytes == Data("DNS — stopped\n".utf8))
    }

    @Test func cancelledStartReplyKeepsPreviouslyVerifiedReport() async {
        let core = CheckFixture()
        core.phase = .stopped
        let model = core.window()
        await model.refresh()
        let previous = model.text
        #expect(!previous.isEmpty)
        core.cancelDuringStart = true

        await Task { @MainActor in
            await model.start(.series)
        }.value

        #expect(core.starts == 1)
        #expect(core.reads == 1)
        #expect(model.job?.phase == .stopped)
        #expect(model.text == previous)
        #expect(model.available && !model.busy && model.problem == nil)
    }

    @Test func staleCursorAndInterruption() async {
        let core = CheckFixture()
        core.phase = .running
        core.stale = 1
        let model = core.window()
        await model.refresh()
        #expect(core.reads == 2)
        #expect(model.canStop)
        core.stale = 4
        await model.refresh()
        #expect(!model.canStop)
        #expect(model.text == "DNS — running\n")
        core.offline = true
        await model.refresh()
        #expect(!model.available)
        core.offline = false
        core.session = "two"
        await model.refresh()
        #expect(!model.canStart && !model.canStop)
        core.session = "one"
        core.revision = 2
        await model.refresh()
        #expect(!model.available)
        core.revision = 4
        core.phase = .interrupted
        await model.refresh()
        #expect(model.job?.phase == .interrupted)
    }

    @Test func retryAdoptsReplacementOnlyForTheSameAttempt() async {
        let core = CheckFixture()
        core.phase = .running
        let model = core.window()
        await model.refresh()
        #expect(model.job?.stamp.id == "job")
        core.jobID = "replacement"
        core.generation = 2
        core.phase = .queued
        core.revision = 1
        core.instance = "other-core"
        await model.refresh()
        #expect(!model.available && model.job?.stamp.id == "job")
        core.instance = "core"
        core.attempt = 2
        await model.refresh()
        #expect(!model.available && model.job?.stamp.id == "job")
        core.attempt = 1
        await model.refresh()
        #expect(model.available && model.canStop && model.job?.stamp.id == "replacement")
    }

    @Test func staleJobCannotReturnAfterAuthoritativeReplacement() async {
        let core = CheckFixture()
        core.phase = .running
        let model = core.window()
        await model.refresh()

        core.jobID = "replacement"
        core.generation = 2
        core.revision = 1
        core.stale = core.reads + 2
        await model.refresh()
        #expect(!model.available)

        core.jobID = "job"
        core.generation = 1
        core.revision = 100
        await model.refresh()
        #expect(!model.available && !model.canStop)

        core.jobID = "replacement"
        core.generation = 2
        core.revision = 1
        await model.refresh()
        #expect(model.canStop && model.job?.stamp.id == "replacement")

        core.jobID = "job"
        core.revision = 101
        await model.refresh()
        #expect(!model.canStop && model.job?.stamp.id == "replacement")
    }

    @Test func recoveryRequiresFreshPermissionAndProof() async {
        let target = VPNRecovery.Target(owner: "app", attempt: "one")
        var state = VPNRecovery.Status.permitted(target)
        var calls = 0
        let recovery = VPNRecovery(current: { state }, cleanup: { _ in
            calls += 1
            if calls == 2 { state = .cleared(target) }
        })
        await recovery.inspect()
        recovery.cancel()
        await recovery.confirm()
        #expect(calls == 0)
        await recovery.inspect()
        state = .permitted(.init(owner: "other", attempt: "one"))
        await recovery.confirm()
        #expect(calls == 0)
        state = .permitted(target)
        await recovery.inspect()
        state = .permitted(.init(owner: "app", attempt: "two"))
        await recovery.confirm()
        #expect(calls == 0)
        state = .permitted(target)
        await recovery.inspect()
        await recovery.confirm()
        #expect(calls == 1)
        #expect(recovery.message != "Cleanup verified.")
        await recovery.inspect()
        await recovery.confirm()
        #expect(calls == 2)
        #expect(recovery.message == "Cleanup verified.")
    }
}

@Test func c05SnapshotReportsObservationAndRejectsMismatchedBinding() throws {
    let fixture = """
    {"version":1,"result":{"instance":"core","session":"current","attempt":1,"event_drops":4,
    "snapshot":{"status":{"State":"connected","Attempt":1,
    "Session":{"id":"current","active":true,"mode":"vpn"}}}}}
    """
    let report = try VPNDiagnosticsSnapshot.report(from: Data(fixture.utf8), translate: { $0 })
    #expect(report.contains("Core reports a connected VPN session."))
    #expect(report.contains("Network checks are unavailable."))
    #expect(report.contains("Dropped Core events: 4"))
    for bad in [fixture.replacingOccurrences(of: #""id":"current""#, with: #""id":"previous""#),
                fixture.replacingOccurrences(of: #""version":1"#, with: #""version":2"#),
                fixture.replacingOccurrences(of: #""active":true"#, with: #""active":false"#)] {
        #expect(throws: CocoaError.self) {
            try VPNDiagnosticsSnapshot.report(from: Data(bad.utf8), translate: { $0 })
        }
    }
}
