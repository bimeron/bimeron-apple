import BimeronDaemon
import Foundation
import Testing
@testable import BimeronApp

private actor InitialStatusGate {
    var waiting = false
    private var reply: CheckedContinuation<Void, Never>?
    func read() async {
        waiting = true
        await withCheckedContinuation { reply = $0 }
    }
    func finish() { reply?.resume(); reply = nil }
}

@Test(arguments: ["en", "ru"])
@MainActor func initialStatusReadDoesNotOfferRetryBeforeAFailure(language: String) async throws {
    let settings = try IsolatedAppSettings()
    let gate = InitialStatusGate()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        await gate.read()
        throw DaemonError.unavailable
    }), launch: { Issue.record("Status reading must not launch Core") })
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, preferredLanguages: [language], connection: connection)
    #expect(!model.canRefreshVPNStatus)
    #expect(model.profilesStatusKey == "Checking VPN status…")
    let reading = Task { await connection.refresh() }
    while !(await gate.waiting) { await Task.yield() }
    #expect(!model.canRefreshVPNStatus)
    #expect(model.profilesStatusKey == "Checking VPN status…")
    await gate.finish()
    await reading.value
    #expect(connection.state == .unknown)
    #expect(model.canRefreshVPNStatus)
    #expect(model.profilesStatusKey != "Checking VPN status…")
}
