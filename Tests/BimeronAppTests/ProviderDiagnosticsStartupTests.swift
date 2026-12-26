import Foundation
import Testing
@testable import BimeronApp

@Test @MainActor func providerDiagnosticsEnrollmentRevokesOwnerAndDefaultLeavesOptionsEmpty() throws {
    let provider = NSObject()
    var options: [String: NSObject] = [:]
    let disabled = ProviderDiagnosticsStartup()
    #expect(disabled.prepare(configurationID: "one", session: provider, options: &options) == nil)
    #expect(options["diagnostics_owner"] == nil)

    let startup = ProviderDiagnosticsStartup(enabled: true)
    let first = try #require(startup.prepare(configurationID: "one", session: provider, options: &options))
    #expect((options["diagnostics_owner"] as? Data) == first.owner)
    #expect(first.owner.count == 32)
    #expect(startup.matches(first, configurationID: "one", session: provider))
    #expect(!startup.matches(first, configurationID: "two", session: provider))
    #expect(!startup.matches(first, configurationID: "one", session: NSObject()))
    let second = try #require(startup.prepare(configurationID: "one", session: provider, options: &options))
    #expect(first.owner != second.owner)
    #expect(!startup.matches(first, configurationID: "one", session: provider))
    startup.revoke()
    #expect(!startup.matches(second, configurationID: "one", session: provider))
}

@Test @MainActor func providerDiagnosticsRunsOwnedLocalSessionAndRejectsLateCommands() async throws {
    let provider = NSObject()
    let startup = ProviderDiagnosticsStartup(enabled: true)
    var options: [String: NSObject] = [:]
    let enrollment = try #require(startup.prepare(configurationID: "fixture", session: provider, options: &options))
    let owner = try #require(options["diagnostics_owner"] as? Data)
    func ownsConnection() -> Bool { startup.matches(enrollment, configurationID: "fixture", session: provider) }

    var commands: [String] = []
    var jobID: String?
    var rejectStart = true
    let send: VPNDiagnosticsProviderTransport.Exchange = { bytes in
        let request = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let command = try #require(request["command"] as? String)
        #expect(request["diagnostics_owner"] as? String == owner.base64EncodedString())
        commands.append(command)
        let scope: [String: Any] = ["instance": "fixture", "session": "vpn", "attempt": 1]
        var result = scope
        switch command {
        case "snapshot":
            result["event_drops"] = 0
            result["local_diagnostics"] = true
            result["snapshot"] = ["status": ["State": "connected", "Attempt": 1,
                                             "Session": ["id": "vpn", "active": true, "mode": "vpn"]]]
            result["job_id"] = jobID
        case "start", "result":
            if command == "start" {
                #expect(request["mode"] as? String == "local")
                if rejectStart { return Data(#"{"version":1,"error":"unauthorized"}"#.utf8) }
                jobID = "fixture-job"
            } else {
                #expect(request["job_id"] as? String == jobID)
            }
            result["mode"] = "local"
            result["job_id"] = jobID
            result["phase"] = "complete"
            result["completed"] = 1
            result["local"] = "connected"
        default:
            Issue.record("Unexpected diagnostic command")
            return nil
        }
        return try JSONSerialization.data(withJSONObject: ["version": 1, "result": result])
    }
    let discovered = try await VPNDiagnosticsProviderTransport.discover(enableProviderJobs: true, startupOwner: owner,
                                                                        ownsConnection: ownsConnection, sendProviderMessage: send)
    let capability = try #require(discovered)
    let guarded = VPNDiagnosticsProviderTransport.exchange(enableProviderJobs: true, capability: capability,
        currentCapability: { ownsConnection() ? capability : nil }, ownsConnection: ownsConnection, sendProviderMessage: send)
    let exchange = try #require(guarded)
    let ownedSender = PacketTunnelController.ownedDiagnosticsSender(ownsConnection: ownsConnection, send: send)
    let session = VPNDiagnosticsLocalSession.make(capability: capability, snapshot: {
        let reply = try await ownedSender(capability.request(.snapshot))
        let data = try #require(reply)
        let decoded = try JSONDecoder().decode(VPNDiagnosticsSnapshot.self, from: data)
        return try #require(decoded.result)
    }, exchange: exchange, translate: { $0 })
    await session.model.refresh()
    #expect(session.model.supportedChecks == [.local])
    await session.model.start(.local)
    #expect(session.model.problem != nil && session.model.job == nil)
    #expect(commands == ["snapshot", "snapshot", "snapshot", "start"])

    rejectStart = false
    await session.model.refresh()
    await session.model.start(.local)
    #expect(session.model.job?.phase == .completed)
    #expect(session.model.text == "VPN connected")
    #expect(commands == ["snapshot", "snapshot", "snapshot", "start", "snapshot", "snapshot",
                         "start", "snapshot", "result"])

    let replacement = NSObject()
    var replacementOptions: [String: NSObject] = [:]
    _ = try #require(startup.prepare(configurationID: "fixture", session: replacement, options: &replacementOptions))
    let verified = session.model.text
    let before = commands
    await session.model.refresh()
    #expect(session.model.problem != nil && session.model.text == verified)
    await #expect(throws: CocoaError.self) { try await exchange(capability.request(.result("fixture-job"))) }
    #expect(commands == before)
}
