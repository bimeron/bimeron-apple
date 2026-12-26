import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test @MainActor func renderA14ReportAfterExportRefusalAndCancellation() throws {
    let report = "Report schema 1, revision 6\njob_id: fixture-job\nseries_partial"
    let state = VPNDiagnosticsExportState()
    state.export(report) { visible in
        #expect(visible == report)
        throw CocoaError(.fileWriteNoPermission)
    }
    #expect(state.failed)
    state.export(report, write: nil)
    #expect(state.failed)
    try saveA14HostedView(VPNDiagnosticsReportView(text: report, problem: nil, translate: { $0 },
                                                  exportState: state), screen: "215-export-refused")

    var copied = ""
    state.export(report) { copied = $0 }
    #expect(copied == report)
    #expect(!state.failed)
}

@Test(arguments: ["cancelled", "refused"])
@MainActor func renderA14RecoveryAfterDecision(outcome: String) async throws {
    let target = VPNRecovery.Target(owner: "fixture-owner", attempt: "fixture-attempt")
    var attempts: [VPNRecovery.Target] = []
    let recovery = VPNRecovery(current: { .permitted(target) }, cleanup: {
        attempts.append($0)
        throw CocoaError(.fileWriteNoPermission)
    })
    await recovery.inspect()
    #expect(recovery.pending == target)
    if outcome == "cancelled" {
        recovery.cancel()
        #expect(attempts.isEmpty)
        #expect(recovery.message == nil)
    } else {
        await recovery.confirm()
        #expect(attempts == [target])
        #expect(recovery.message == "Cleanup unconfirmed. Retry or open System Settings.")
    }
    #expect(recovery.pending == nil)
    let model = VPNDiagnostics(binding: .init(instance: "fixture", session: "current", attempt: 1),
                               client: .init(supportedChecks: Set(VPNCheck.Kind.allCases), snapshot: { _ in nil },
                                             report: { _ in throw CocoaError(.fileReadUnknown) },
                                             start: { _, _, _ in throw CocoaError(.fileReadUnknown) },
                                             stop: { _ in Issue.record("No check should stop") }))
    await model.refresh()
    let session = VPNDiagnosticsSession(model: model, recovery: recovery, openSettings: {
        Issue.record("Must not open settings")
    })
    try saveA14HostedView(VPNDiagnosticsSnapshotView(snapshot: { nil }, statistics: EmptyView(),
                                                    translate: { $0 }, session: session),
                          screen: "209-recovery-\(outcome)")
}
