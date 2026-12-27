import Foundation
import Testing
@testable import BimeronApp

private let fixture = #"{"version":1,"result":{"instance":"ABCDEFGHIJKLMNOPQRSTUVWXYZ","session":"0123456789abcdef0123456789abcdef","attempt":1,"event_drops":0,"snapshot":{"status":{"State":"connected","Attempt":1,"Since":"2026-12-21T12:00:00Z","LastError":"","Session":{"id":"0123456789abcdef0123456789abcdef","active":true,"mode":"vpn","ipv6":"enable","kill_switch_requested":false,"server_tcp":"192.0.2.1:443"}},"counters":{"tcp_total":4,"tcp_active":1,"tcp_failed":0,"udp_total":2,"udp_active":0,"udp_failed":1,"dns_queries":2,"dns_failed":0,"bytes_up":100,"bytes_down":200,"routed_proxy":2,"routed_direct":1,"routed_block":0}}}}"#

@Test func providerStatisticsSnapshotBindsCountersToActiveAttempt() throws {
    func result(_ json: String) throws -> ProviderStatisticsSnapshot.Result {
        let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        #expect(reply.version == 1)
        return try #require(reply.result)
    }
    let valid = try result(fixture)
    #expect(valid.identity != nil)
    #expect(valid.snapshot.counters?.traffic?.bytesDown == 200)
    #expect(valid.snapshot.counters?.details == .init(tcp: 4, udp: 2, dns: 2, routes: 3,
        tcpActive: 1, tcpFailed: 0, udpActive: 0, udpFailed: 1, dnsFailed: 0,
        routedProxy: 2, routedDirect: 1, routedBlock: 0))
    #expect(try result(fixture.replacingOccurrences(of: #""Attempt":1"#, with: #""Attempt":2"#)).identity == nil)
    #expect(try result(fixture.replacingOccurrences(of: #""active":true"#, with: #""active":false"#)).identity == nil)
    let missing = try result(fixture.replacingOccurrences(of: #""bytes_up":100"#, with: #""bytes_up":100,"unavailable":true"#))
    #expect(missing.snapshot.counters?.traffic == nil)
    #expect(missing.snapshot.counters?.details == nil)
}

@Test func providerIdentityChangesFenceLateProbeAndTraffic() throws {
    let variants = [
        fixture.replacingOccurrences(of: "ABCDEFGHIJKLMNOPQRSTUVWXYZ", with: "second-instance"),
        fixture.replacingOccurrences(of: "0123456789abcdef0123456789abcdef", with: "second-session"),
        fixture.replacingOccurrences(of: #""attempt":1"#, with: #""attempt":2"#)
            .replacingOccurrences(of: #""Attempt":1"#, with: #""Attempt":2"#)
    ]
    let decoder = JSONDecoder()
    func decode(_ json: String) throws -> ProviderStatisticsSnapshot.Result {
        let reply = try decoder.decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        return try #require(reply.result)
    }
    let old = try decode(fixture)
    for variant in variants {
        var observations = SessionObservations()
        let new = try decode(variant)
        #expect(old.identity != new.identity)
        let first = observations.observe(identity: old.identity, counters: old.snapshot.counters?.traffic,
                                         details: nil, endpoint: "fixture", at: .zero)
        let request = try #require(first)
        let next = observations.observe(identity: new.identity, counters: new.snapshot.counters?.traffic,
                                        details: nil, endpoint: "fixture", at: .seconds(1))
        #expect(next != nil)
        observations.complete(request, latency: .milliseconds(5), at: .seconds(2))
        #expect(observations.latency.state == .pending)
        #expect(observations.statistics.latest?.rate == nil)
    }
}

@Test func networkExtensionSourceIsRetainedInSafeEventLog() {
    let entry = LogEntry(message: "unstructured fixture", origin: .networkExtension)
    let snapshot = DiagnosticSnapshot(entries: [entry], profileCount: 0)
    let report = snapshot.text(includeFreeText: false, format: .eventLog)
    #expect(report.contains("source=networkExtension"))
    #expect(!report.contains("unstructured fixture"))
}

@Test func providerStatisticsRejectsSessionsOutsideVPNMode() throws {
    let variants = [
        fixture.replacingOccurrences(of: #""mode":"vpn""#, with: #""mode":"proxy""#),
        fixture.replacingOccurrences(of: #""mode":"vpn","#, with: "")
    ]
    for json in variants {
        let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        let result = try #require(reply.result)
        #expect(result.identity == nil)
    }
}

@Test func retryNowRequiresExplicitCapabilityAndExactLiveBackoff() throws {
    let tunnel = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let now = Date(timeIntervalSince1970: 0)
    let next = "2026-12-21T12:00:00.123Z"
    let waiting = fixture.replacingOccurrences(of: #""State":"connected""#,
        with: #""State":"reconnecting","ReconnectPhase":"waiting","NextAttemptAt":""# + next + #"""#)
    let supported = waiting.replacingOccurrences(of: #""event_drops":0"#, with: #""event_drops":0,"retry_now":true"#)
    func target(_ json: String, at date: Date = Date(timeIntervalSince1970: 0)) throws -> PacketTunnelRetryTarget? {
        let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        return reply.acceptedResult?.retryTarget(tunnel: tunnel, now: date)
    }
    #expect(try target(waiting) == nil)
    #expect(try target(supported.replacingOccurrences(of: #""waiting""#, with: #""connecting""#)) == nil)
    #expect(try target(supported.replacingOccurrences(of: #""Attempt":1"#, with: #""Attempt":2"#)) == nil)
    let candidate = try target(supported, at: now)
    let live = try #require(candidate)
    #expect(try target(supported, at: live.deadline) == nil)
    let jsonObject = try JSONSerialization.jsonObject(with: live.request())
    let request = try #require(jsonObject as? [String: NSObject])
    #expect(request["command"] as? String == "retry_now")
    #expect(request["next_attempt_at"] as? String == next)
    #expect(request["instance"] as? String == live.core.instance)
    #expect(request["session"] as? String == live.core.session)
    #expect(request["attempt"] as? Int == live.core.attempt)
    #expect(PacketTunnelRetryTarget.acceptsReply(Data(#"{"version":1,"result":{"accepted":true}}"#.utf8)))
    #expect(!PacketTunnelRetryTarget.acceptsReply(Data(#"{"version":1,"error":"stale_binding"}"#.utf8)))
}


@Test func providerStatisticsKeepsPartialDetailsWithoutInventingRouteTotals() throws {
    let json = fixture
        .replacingOccurrences(of: #""routed_direct":1,"#, with: "")
        .replacingOccurrences(of: #""tcp_active":1"#, with: #""tcp_active":-1"#)
        .replacingOccurrences(of: #""dns_failed":0"#, with: #""dns_failed":-1"#)
        .replacingOccurrences(of: #""routed_block":0"#, with: #""routed_block":-1"#)
    let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
    let details = try #require(reply.acceptedResult?.snapshot.counters?.details)
    #expect(details.tcp == 4)
    #expect(details.tcpActive == nil)
    #expect(details.udpActive == 0)
    #expect(details.dnsFailed == nil)
    #expect(details.routedProxy == 2)
    #expect(details.routedDirect == nil)
    #expect(details.routedBlock == nil)
    #expect(details.routes == nil)
}

@Test func providerStatisticsPreservesLongCountsAndRejectsOverflowingRouteTotal() throws {
    func details(direct: Int) throws -> SessionObservations.Details {
        let json = fixture.replacingOccurrences(of: #""routed_proxy":2,"routed_direct":1"#,
                                                with: """
                                                "routed_proxy":\(Int64.max),"routed_direct":\(direct)
                                                """)
        let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        return try #require(reply.acceptedResult?.snapshot.counters?.details)
    }
    #expect(try details(direct: 0).routes == Int64.max)
    let overflow = try details(direct: 1)
    #expect(overflow.routedProxy == Int64.max)
    #expect(overflow.routedDirect == 1)
    #expect(overflow.routes == nil)
}
