import Foundation
import Testing
@testable import BimeronApp

@Test(.enabled(if: ProcessInfo.processInfo.environment["BIMERON_C05_DIAGNOSTICS_EXPORT_DIR"] != nil,
               "Requires raw JSON from the C05 provider ABI harness"))
@MainActor func diagnosticsReplayRawC05ProviderExchange() async throws {
    let output = try #require(ProcessInfo.processInfo.environment["BIMERON_C05_DIAGNOSTICS_EXPORT_DIR"])
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    var expected = [
        "snapshot-idle", "snapshot-idle", "snapshot-idle", "start", "snapshot-job", "result",
        "snapshot-job", "cancel", "snapshot-job", "result-cancelled"
    ]
    let providerSession = try await VPNDiagnosticsOfflineWire.providerSession(enableOfflineFixtureJobs: true) { request in
        let name = try #require(expected.first, "Unexpected extra wire request")
        expected.removeFirst()
        let recordedRequest = try Data(contentsOf: directory.appending(path: "\(name).request.json"))
        let recorded = try #require(JSONSerialization.jsonObject(with: recordedRequest) as? NSDictionary)
        let actual = try #require(JSONSerialization.jsonObject(with: request) as? NSDictionary)
        try #require(actual == recorded, "Request differs from the C05 harness for \(name)")
        return try Data(contentsOf: directory.appending(path: "\(name).json"))
    }

    let session = try #require(providerSession)
    let settings = try IsolatedAppSettings()
    let app = try isolatedActionModel(settings: settings)
    let profiles = ProfilesView(model: app, add: {}, edit: { _ in }, remove: {}, diagnosticsSession: session)
    let screen = profiles.diagnostics(selectedTab: .details)
    let model = try #require(screen.session?.model)
    await model.refresh()
    #expect(model.canStart)
    await model.start(.quick)
    #expect(model.canStop)
    #expect(model.text.contains("DNS: nodata"))
    #expect(model.job?.outcomes == [.noAddress])
    await model.stop()
    #expect(model.job?.phase == .stopped)
    #expect(model.text.contains("phase: cancelled"))
    #expect(model.text.contains("ICMP: unavailable"))
    #expect(expected.isEmpty)
}
