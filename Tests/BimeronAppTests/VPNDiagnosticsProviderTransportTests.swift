import Foundation
import Testing
@testable import BimeronApp

// C05 bf3d2ce apple/Tests/Diagnostics/main.swift uses this synthetic startup owner.
// The Core harness deliberately does not export owner-bearing requests.
private let fixtureOwner = Data(repeating: 42, count: 32)
private let connectedSnapshot = """
{"version":1,"result":{"instance":"instance","session":"fixture-session","attempt":1,"event_drops":0,
"local_diagnostics":true,"snapshot":{"status":{"State":"connected","Attempt":1,
"Session":{"id":"fixture-session","active":true,"mode":"vpn"}}}}}
"""

@MainActor private func ownedCapability() async throws -> VPNDiagnosticsProviderTransport.Capability {
    let capability = try await VPNDiagnosticsProviderTransport.discover(
        enableProviderJobs: true, startupOwner: fixtureOwner, ownsConnection: { true },
        sendProviderMessage: { _ in Data(connectedSnapshot.utf8) }
    )
    return try #require(capability)
}

@Test @MainActor func providerJobExchangeRejectsUnconfirmedOrUnownedCommands() async throws {
    let capability = try await ownedCapability()
    var current: VPNDiagnosticsProviderTransport.Capability? = capability
    var ownsConnection = true
    var sent: [Data] = []
    let send: VPNDiagnosticsProviderTransport.Exchange = { data in
        sent.append(data)
        return Data(#"{"version":1,"result":{}}"#.utf8)
    }
    let disabled = VPNDiagnosticsProviderTransport.exchange(
        capability: capability, currentCapability: { current }, ownsConnection: { ownsConnection },
        sendProviderMessage: send
    )
    #expect(disabled == nil)
    let unconfirmed = VPNDiagnosticsProviderTransport.exchange(
        enableProviderJobs: true, capability: nil, currentCapability: { current },
        ownsConnection: { ownsConnection }, sendProviderMessage: send
    )
    #expect(unconfirmed == nil)

    let authorized = VPNDiagnosticsProviderTransport.exchange(
        enableProviderJobs: true, capability: capability, currentCapability: { current },
        ownsConnection: { ownsConnection }, sendProviderMessage: send
    )
    let exchange = try #require(authorized)
    let start = try capability.request(.start)
    let valid = try #require(JSONSerialization.jsonObject(with: start) as? [String: Any])
    for change in [
        ["attempt": 2], ["mode": "offline"], ["mode": NSNull()], ["diagnostics_owner": NSNull()],
        ["diagnostics_owner": Data(repeating: 43, count: 32).base64EncodedString()],
        ["command": "cancel"], ["command": "retry_now"], ["command": "snapshot"]
    ] as [[String: Any]] {
        let invalid = try JSONSerialization.data(withJSONObject: valid.merging(change) { _, new in new })
        await #expect(throws: (any Error).self) { try await exchange(invalid) }
    }
    current = nil
    await #expect(throws: CocoaError.self) { try await exchange(start) }
    current = capability
    ownsConnection = false
    await #expect(throws: CocoaError.self) { try await exchange(start) }
    #expect(sent.isEmpty)

    ownsConnection = true
    let reply = try await exchange(start)
    #expect(reply != nil)
    #expect(sent == [start])
}

@Test @MainActor func providerJobReplyIsDiscardedWhenAcknowledgedOwnerChanges() async throws {
    let capability = try await ownedCapability()
    var ownsConnection = true
    let authorized = VPNDiagnosticsProviderTransport.exchange(
        enableProviderJobs: true, capability: capability, currentCapability: { capability },
        ownsConnection: { ownsConnection }, sendProviderMessage: { _ in
            ownsConnection = false
            return Data(#"{"version":1,"result":{}}"#.utf8)
        }
    )
    let exchange = try #require(authorized)
    let result = try capability.request(.result("job"))
    await #expect(throws: CocoaError.self) { try await exchange(result) }
}

@Test @MainActor func controllerDeniesDiagnosticJobsBeforeAccessingProvider() async throws {
    let controller = PacketTunnelController(bundleID: "test.fixture", reader: TunnelAckReader { _ in
        Issue.record("Disabled jobs must not read ownership")
        return nil
    }, issueTicket: { _ in Issue.record("Diagnostics must not issue an enrollment ticket") })
    let capability = try await ownedCapability()
    let disabled = controller.diagnosticJobExchange(capability: capability, currentCapability: {
        Issue.record("Disabled jobs must not resolve capability")
        return capability
    })
    #expect(disabled == nil)
}

@Test @MainActor func ownedLocalWireMatchesC05HarnessFrames() async throws {
    let owner = fixtureOwner.base64EncodedString()
    let scope = "\"version\":1,\"instance\":\"instance\",\"session\":\"fixture-session\",\"attempt\":1,\"diagnostics_owner\":\"\(owner)\""
    var exchanges = [
        ("{\"version\":1,\"command\":\"snapshot\",\"diagnostics_owner\":\"\(owner)\"}", connectedSnapshot),
        ("{\(scope),\"command\":\"start\",\"mode\":\"local\"}",
         #"{"version":1,"result":{"instance":"instance","session":"fixture-session","attempt":1,"mode":"local","job_id":"job","phase":"running","completed":0}}"#),
        ("{\(scope),\"command\":\"result\",\"job_id\":\"job\"}",
         #"{"version":1,"result":{"instance":"instance","session":"fixture-session","attempt":1,"mode":"local","job_id":"job","phase":"complete","completed":1,"local":"connected"}}"#),
        ("{\(scope),\"command\":\"cancel\",\"job_id\":\"job\"}",
         #"{"version":1,"result":{"instance":"instance","session":"fixture-session","attempt":1,"mode":"local","job_id":"job","phase":"complete","completed":1,"local":"connected"}}"#)
    ]
    let send: VPNDiagnosticsProviderTransport.Exchange = { bytes in
        let pair = try #require(exchanges.first)
        exchanges.removeFirst()
        let expected = try #require(JSONSerialization.jsonObject(with: Data(pair.0.utf8)) as? NSDictionary)
        let actual = try #require(JSONSerialization.jsonObject(with: bytes) as? NSDictionary)
        // Report only a boolean to avoid printing owner-bearing maps.
        let matching = actual == expected
        try #require(matching)
        return Data(pair.1.utf8)
    }
    let discovered = try await VPNDiagnosticsProviderTransport.discover(
        enableProviderJobs: true, startupOwner: fixtureOwner, ownsConnection: { true }, sendProviderMessage: send
    )
    let capability = try #require(discovered)
    let authorized = VPNDiagnosticsProviderTransport.exchange(
        enableProviderJobs: true, capability: capability, currentCapability: { capability },
        ownsConnection: { true }, sendProviderMessage: send
    )
    let exchange = try #require(authorized)
    for command in [VPNDiagnosticsProviderTransport.JobCommand.start, .result("job"), .cancel("job")] {
        let response = try await exchange(capability.request(command))
        #expect(response != nil)
    }
    #expect(exchanges.isEmpty)
}

@Test @MainActor func ownedLocalDiscoveryRequiresStartupOwnerAndProviderEvidence() async throws {
    var requests = 0
    let send: VPNDiagnosticsProviderTransport.Exchange = { _ in
        requests += 1
        let publicReply = connectedSnapshot.replacingOccurrences(of: #""local_diagnostics":true,"#, with: "")
        return Data(publicReply.utf8)
    }
    let disabled = try await VPNDiagnosticsProviderTransport.discover(
        startupOwner: fixtureOwner, ownsConnection: { true }, sendProviderMessage: send
    )
    let missingOwner = try await VPNDiagnosticsProviderTransport.discover(
        enableProviderJobs: true, startupOwner: nil, ownsConnection: { true }, sendProviderMessage: send
    )
    #expect(disabled == nil && missingOwner == nil && requests == 0)
    let missingCapability = try await VPNDiagnosticsProviderTransport.discover(
        enableProviderJobs: true, startupOwner: fixtureOwner, ownsConnection: { true }, sendProviderMessage: send
    )
    #expect(missingCapability == nil && requests == 1)
}
