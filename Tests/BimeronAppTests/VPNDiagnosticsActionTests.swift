import Foundation
import Testing
@testable import BimeronApp

@Test @MainActor func diagnosticsSaveKeepsVisibleTextAcrossDestinationSelection() {
    var visible = "Частичный отчёт — DNS\n"
    let displayed = visible
    let path = URL(fileURLWithPath: "/fixture/diagnostics.txt")
    let state = VPNDiagnosticsExportState()
    var written: [Data] = []

    state.save(visible, chooseDestination: {
        visible = "Replacement report"
        return path
    }, write: { text, destination in
        #expect(destination == path)
        written.append(Data(text.utf8))
        throw CocoaError(.fileWriteNoPermission)
    })
    #expect(written == [Data(displayed.utf8)])
    #expect(state.failed)

    state.save(visible, chooseDestination: { nil }, write: { _, _ in
        Issue.record("Cancel must not write")
    })
    #expect(state.failed)

    state.save(visible, chooseDestination: { path }, write: { text, _ in
        written.append(Data(text.utf8))
    })
    #expect(written == [Data(displayed.utf8), Data(visible.utf8)])
    #expect(!state.failed)
}

@Test func recoveryExplanationUsesFixedReasonsAndExplainsCancellation() {
    let details = VPNRecoveryExplanation.lines(for: "Core: stopping; cleanup pending")
    #expect(details.first == "VPN cleanup is still pending.")
    #expect(details.contains("Recovery checks and may remove residual settings for this VPN attempt. Network access may change."))
    #expect(details.last == "Cancel leaves the tunnel unchanged.")
    let unknown = VPNRecoveryExplanation.lines(for: "unexpected: fixture-secret")
    #expect(unknown.first == "VPN cleanup could not be confirmed.")
    #expect(!unknown.joined().contains("fixture-secret"))
}

@Test func recoveryDialogResolvesRussianMessages() {
    let reportKeys = [
        "Recover this VPN tunnel?",
        "VPN recovery is unavailable because the current tunnel could not be verified.",
        "Tunnel status changed. Check again.",
        "VPN Recovery",
        "VPN recovery verified.",
        "VPN recovery could not be confirmed. Check the tunnel status and retry."
    ]
    let reasons: [String?] = [
        nil,
        "Core: stopping; cleanup pending",
        "The VPN operation has an unknown outcome. Reopen Bimeron if it does not finish."
    ]
    let keys = Set(reportKeys + reasons.flatMap { VPNRecoveryExplanation.lines(for: $0) })
    for key in keys {
        #expect(Localization.text(key, language: "ru") != key, "\(key)")
        #expect(Localization.text(key, language: "en") == key, "\(key)")
    }
}

@Test func diagnosticsControlsAndOutcomesResolveInRussian() {
    let labels = VPNDiagnosticsTab.allCases.map(\.rawValue) + VPNCheck.Kind.allCases.map(\.rawValue)
    let keys = labels + [
        "Run in background", "Clean up this tunnel?", "Clean up",
        "Remove residual network settings for this VPN attempt. Network access may change.",
        "Check recovery options", "System Settings", "Refresh", "Copy",
        "Diagnostics are unavailable for this connection.",
        "Core reports a connected VPN session.", "VPN connected",
        "Network checks are unavailable.", "Dropped Core events",
        "Check interrupted or unavailable. Showing the last verified report.",
        "Recovery unavailable. Retry or open System Settings.",
        "Cleanup verified.", "Cleanup unconfirmed. Retry or open System Settings.",
        "Tunnel status changed. Check again.", "Export failed. Try again.",
        "queued", "running", "stopping", "stopped", "interrupted", "completed",
        "No address", "Timeout", "DNS timeout", "Skipped"
    ]
    for key in keys {
        #expect(Localization.text(key, language: "en") == key, "\(key)")
        #expect(Localization.text(key, language: "ru") != key, "\(key)")
    }
}

@Test @MainActor func recoveryPanelUsesOnlyVerifiedSnapshotFacts() async {
    let report = VPNDiagnosticsSnapshotState()
    let verified = Data("""
    {"version":1,"result":{"instance":"fixture","session":"current","attempt":1,"event_drops":0,
    "snapshot":{"status":{"State":"connected","Attempt":1,
    "Session":{"id":"current","active":true,"mode":"vpn"}}}}}
    """.utf8)
    await report.refresh({ verified }, translate: { $0 })
    #expect(report.recovery == DiagnosticsRecoverySnapshot(vpn: .connected))
    await report.refresh({ nil }, translate: { $0 })
    #expect(report.recovery == DiagnosticsRecoverySnapshot())
    #expect(report.problem != nil)
}

@Test @MainActor func cancelledSnapshotCannotReplaceVerifiedReport() async throws {
    let state = VPNDiagnosticsSnapshotState()
    let original = """
    {"version":1,"result":{"instance":"fixture","session":"current","attempt":1,"event_drops":0,
    "snapshot":{"status":{"State":"connected","Attempt":1,
    "Session":{"id":"current","active":true,"mode":"vpn"}}}}}
    """
    await state.refresh({ Data(original.utf8) }, translate: { $0 })
    let lastReport = state.text
    #expect(lastReport.contains("Dropped Core events: 0"))
    let replacement = original.replacingOccurrences(of: #""event_drops":0"#, with: #""event_drops":9"#)
    await Task { @MainActor in
        await state.refresh({
            withUnsafeCurrentTask { $0?.cancel() }
            return Data(replacement.utf8)
        }, translate: { $0 })
    }.value
    #expect(state.text == lastReport)
    #expect(state.recovery == DiagnosticsRecoverySnapshot())
    #expect(state.problem != nil)
}
