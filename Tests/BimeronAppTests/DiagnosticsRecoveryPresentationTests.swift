import Testing
@testable import BimeronApp

@Test func recoveryFactsRemainUnknownWithoutIndependentEvidence() {
    #expect(DiagnosticsRecoverySnapshot().rows(translate: { $0 }) ==
            ["Recovery status unknown", "Recovery status unknown", "Recovery status unknown"])
    let connected = DiagnosticsRecoverySnapshot(vpn: .connected)
    #expect(connected.rows(translate: { $0 }) ==
            ["Core: connected", "Recovery status unknown", "Recovery status unknown"])
    let partial = DiagnosticsRecoverySnapshot(vpn: .stopped, dns: .outsideTunnel, protection: .inactive)
    #expect(partial.rows(translate: { $0 }) ==
            ["Not connected", "DNS uses a route outside the tunnel", "Protection inactive"])
}

@Test @MainActor func recoveryActionRechecksItsDisplayedTargetBeforeDispatch() async {
    var current = "first-attempt"
    let displayed = current
    var dispatched: [String] = []
    let action = DiagnosticsRecoveryAction(isCurrent: { current == displayed }, run: { dispatched.append(displayed) })
    await action.perform()
    current = "next-attempt"
    await action.perform()
    #expect(dispatched == ["first-attempt"])
}
