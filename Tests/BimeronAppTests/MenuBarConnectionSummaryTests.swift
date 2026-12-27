import BimeronDaemon
import BimeronStatistics
import Foundation
import Testing
@testable import BimeronApp

@Test func menuSummaryDistinguishesZeroTrafficFromMissingAndTransitionSamples() {
    let locale = Locale(identifier: "en_US")
    var statistics = ConnectionStatistics(staleAfter: .seconds(10), historyLimit: 2, eventLimit: 0)
    let token = statistics.confirm(.init(instance: "fixture", session: "session"))
    for (index, instant) in [Duration.zero, .seconds(1)].enumerated() {
        statistics.observe(token: token, sequence: UInt64(index), at: instant,
                           status: .connected, counters: .init(bytesUp: 0, bytesDown: 0))
    }
    let connected = MenuBarConnectionSummary(state: .connected, status: "Connected", statistics: statistics,
                                             recovery: nil, locale: locale, translate: { $0 })
    #expect(connected.status == "Status: Connected")
    #expect(connected.traffic == "Traffic: ↓ 0 B   ↑ 0 B · 0 B/s")

    let missing = MenuBarConnectionSummary(state: .connected, status: "Connected", statistics: nil,
                                           recovery: nil, locale: locale, translate: { $0 })
    #expect(missing.traffic == "Traffic: —")

    let stopping = MenuBarConnectionSummary(state: .stopping, status: "Stopping", statistics: statistics,
                                            recovery: .init(state: "reconnecting", attempt: 2, waitSeconds: 3),
                                            locale: locale, translate: { $0 })
    #expect(stopping.status == "Status: Stopping")
    #expect(stopping.traffic == "Traffic: —")
    #expect(stopping.attempt == nil && stopping.wait == nil)
}

@Test func menuSummaryShowsBoundBackoffWithoutRawProviderText() {
    let summary = MenuBarConnectionSummary(state: .connected, status: "Connected", statistics: nil,
        recovery: .init(state: "reconnecting", reason: "https://fixture.invalid/private", attempt: 2, waitSeconds: 3),
        locale: Locale(identifier: "en_US"), translate: { $0 })
    #expect(summary.status == "Status: Core: reconnecting")
    #expect(summary.attempt == "Attempt 2")
    #expect(summary.wait == "Wait (seconds) 3")
    #expect(summary.traffic == "Traffic: —")
}

@Test func menuRoutesCancellationOnlyThroughGlobalCommand() {
    #expect(MenuBarConnectionSummary.profileAction(.cancelSwitch(UUID())) == nil)
    #expect(MenuBarConnectionSummary.profileAction(.disconnect(nil)) == .disconnect(nil))
    #expect(MenuBarConnectionSummary.profileAction(nil) == nil)
}

@Test(arguments: [
    ["192.0.2.1:443", "", "connected", "vpn", "true", "1", "192.0.2.1:443"],
    ["", "[2001:db8::1]:53", "connected", "vpn", "true", "1", "[2001:db8::1]:53"],
    ["192.0.2.1:443", "192.0.2.1:443", "connected", "vpn", "true", "1", "192.0.2.1:443"],
    ["192.0.2.1:443", "192.0.2.2:53", "connected", "vpn", "true", "1", ""],
    ["host.example:443", "", "connected", "vpn", "true", "1", ""],
    ["https://private@192.0.2.1:443", "", "connected", "vpn", "true", "1", ""],
    ["192.0.2.1:65536", "", "connected", "vpn", "true", "1", ""],
    ["192.0.2.1:443", "", "reconnecting", "vpn", "true", "1", ""],
    ["192.0.2.1:443", "", "connected", "proxy", "true", "1", ""],
    ["192.0.2.1:443", "", "connected", "vpn", "false", "1", ""],
    ["192.0.2.1:443", "", "connected", "vpn", "true", "2", ""]
] as [[String]])
func trayEndpointRequiresOneNumericAddressFromActiveVPN(fields: [String]) throws {
    let payload: [String: Any] = [
        "version": 1, "result": [
            "instance": "fixture", "session": "vpn", "attempt": 1, "event_drops": 0,
            "snapshot": ["status": [
                "State": fields[2], "Attempt": Int(fields[5])!,
                "Session": ["id": "vpn", "active": fields[4] == "true", "mode": fields[3],
                            "server_tcp": fields[0], "server_udp": fields[1]]
            ]]
        ]
    ]
    let decoded = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: JSONSerialization.data(withJSONObject: payload))
    #expect(decoded.acceptedResult?.menuEndpoint == (fields[6].isEmpty ? nil : fields[6]))
}

@Test(arguments: [false, true])
@MainActor func trayMarksReplacementAsTargetUntilNewOwnerIsConfirmed(repeatProfile: Bool) async throws {
    let settings = try IsolatedAppSettings()
    let fixture = TunnelFixture()
    let previousProfile = UUID()
    let destination = repeatProfile ? previousProfile : UUID()
    let previousOwner = try #require(fixture.identity)
    fixture.state = .connected
    fixture.activeProfileID = previousProfile
    fixture.profileOwnership = .init(libraryID: previousProfile, identity: previousOwner)
    let connection = CoreConnection(client: DaemonClient(exchange: { request in
        let payload: [String: Any] = [
            "version": 1, "id": request.id, "instance": "fixture", "daemon_session_guards": true,
            "status": ["State": "connected", "Session": ["id": "vpn", "active": true]]
        ]
        return try DaemonProtocol.decode(JSONSerialization.data(withJSONObject: payload) + Data([10]),
                                         request: request)
    }), launch: { Issue.record("Tray ownership test must not launch Core") })
    let app = AppModel(coreCLI: nil, defaults: settings.defaults, connection: connection, vpn: fixture)
    try #require(!connection.usesPacketTunnel)
    await connection.refresh()
    #expect(connection.state == .connected)
    #expect(app.menuCurrentProfileID == previousProfile)
    #expect(app.menuBarBadge == .connected)

    fixture.state = .connecting
    fixture.activeProfileID = destination
    if repeatProfile {
        #expect(fixture.identity == previousOwner)
        #expect(fixture.profileOwnership == .init(libraryID: destination, identity: previousOwner))
        #expect(app.menuTargetProfileID == destination)
        #expect(app.menuCurrentProfileID == nil)
        #expect(app.menuBarBadge == .none)
    }
    fixture.identity = nil
    #expect(app.menuTargetProfileID == destination)
    #expect(app.menuCurrentProfileID == nil)
    #expect(app.menuBarStatusLabel == app.t("Core: connecting"))

    fixture.state = .connected
    fixture.identity = previousOwner
    let confirmed = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: previousOwner.instanceID)
    fixture.profileOwnership = .confirmed(libraryID: destination, identity: previousOwner,
                                          configurationID: confirmed.profileID.uuidString)
    #expect(fixture.profileOwnership == nil)
    #expect(app.menuCurrentProfileID == nil)
    #expect(app.menuBarBadge == .none)

    fixture.profileOwnership = .confirmed(libraryID: destination, identity: confirmed,
                                          configurationID: confirmed.profileID.uuidString)
    #expect(app.menuCurrentProfileID == nil)
    #expect(app.menuBarBadge == .none)

    fixture.identity = confirmed
    #expect(app.menuTargetProfileID == nil)
    #expect(app.menuCurrentProfileID == destination)
    #expect(app.menuBarBadge == .connected)

    fixture.state = .stopped
    fixture.active = false
    #expect(app.menuTargetProfileID == nil)
    #expect(app.menuCurrentProfileID == nil)
}

@Test @MainActor func trayEndpointExpiresWithoutRefreshAndOldTimerCannotClearReplacement() async {
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let start = ContinuousClock.now
    let oldTimer = AsyncStream<Void>.makeStream()
    let newTimer = AsyncStream<Void>.makeStream()
    let endpoint = TrayEndpointLifetime { deadline in
        let stream = deadline == start + .seconds(10) ? oldTimer.stream : newTimer.stream
        // Model a timer that completes after its observation has already been replaced.
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    let first = endpoint.replace(owner: owner, address: "192.0.2.1:443", at: start)
    #expect(endpoint.current?.address == "192.0.2.1:443")
    let next = endpoint.replace(owner: owner, address: "192.0.2.2:443", at: start + .seconds(1))
    oldTimer.continuation.yield(())
    await first.value
    #expect(endpoint.current?.address == "192.0.2.2:443")

    newTimer.continuation.yield(())
    await next.value
    #expect(endpoint.current == nil)
}
