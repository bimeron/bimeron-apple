import BimeronStatistics
import Darwin
import Foundation

struct ProviderStatisticsSnapshot: Decodable {
    let version: Int
    let result: Result?
    let error: String?

    var acceptedResult: Result? { version == 1 && error == nil ? result : nil }

    // The connected owner is read again after accepting the provider reply.
    func confirmedNetworkInterface(observedOwner: TunnelIdentity,
                                   connectedOwner: TunnelIdentity?) -> NetworkInterfaceSnapshot? {
        guard let name = confirmedNetworkEvidence(observedOwner: observedOwner, connectedOwner: connectedOwner)?.interfaceName else {
            return nil
        }
        let observation = NetworkInterfaceSnapshot(owner: observedOwner, name: name)
        guard observation.confirmedName(activeOwner: connectedOwner) != nil else { return nil }
        return observation
    }

    func confirmedNetworkEvidence(observedOwner: TunnelIdentity,
                                  connectedOwner: TunnelIdentity?) -> NetworkEvidence? {
        guard observedOwner == connectedOwner, let result = acceptedResult,
              result.identity != nil, result.local_diagnostics == true else { return nil }
        return result.provider_network_evidence
    }

    struct NetworkEvidence: Decodable {
        let interfaceName: String?
        let appliedDNSServers: [String]?
        let appliedDNSMatchDomains: [String]?

        // Applied settings alone do not establish effective DNS or protection.
        private enum CodingKeys: String, CodingKey {
            case interfaceName = "interface_name"
            case appliedDNSServers = "dns_servers"
            case appliedDNSMatchDomains = "dns_match_domains"
        }
    }

    struct Result: Decodable {
        let instance: String
        let session: String
        let attempt: Int
        let event_drops: UInt64
        let retry_now: Bool?
        let local_diagnostics: Bool?
        let provider_network_evidence: NetworkEvidence?
        let snapshot: Snapshot

        var recovery: RecoveryPresentation.Reply? {
            .init(identity: CoreAttempt(instance: instance, session: session, attempt: attempt), status: snapshot.status,
                  advertisesRetry: retry_now == true)
        }

        func retryTarget(tunnel: TunnelIdentity, now: Date = .now) -> PacketTunnelRetryTarget? {
            guard let recovery, let backoff = recovery.retryBackoff(at: now) else { return nil }
            return PacketTunnelRetryTarget(tunnel: tunnel, core: recovery.identity,
                                           nextAttemptAt: backoff.nextAttemptAt, deadline: backoff.deadline)
        }

        var menuEndpoint: String? {
            guard identity != nil, let session = snapshot.status.Session else { return nil }
            let reported = [session.server_tcp, session.server_udp].compactMap { $0 }.filter { !$0.isEmpty }
            guard let endpoint = reported.first, reported.allSatisfy({ $0 == endpoint }),
                  Self.isNumericEndpoint(endpoint) else { return nil }
            return endpoint
        }

        private static func isNumericEndpoint(_ text: String) -> Bool {
            guard text.utf8.count <= 53, !text.utf8.contains(0),
                  let colon = text.lastIndex(of: ":") else { return false }
            let port = text[text.index(after: colon)...]
            guard !port.isEmpty, port.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = UInt16(port), number > 0 else { return false }
            let host = text[..<colon]
            if host.first == "[", host.last == "]" {
                var ip = in6_addr()
                return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &ip) == 1
            }
            var ip = in_addr()
            return inet_pton(AF_INET, String(host), &ip) == 1
        }

        var identity: ConnectionStatistics.Identity? {
            guard !instance.isEmpty, !session.isEmpty, attempt >= 0,
                  snapshot.status.State == "connected", snapshot.status.Attempt == attempt,
                  let activeSession = snapshot.status.Session, activeSession.active == true,
                  activeSession.id == session, activeSession.mode == "vpn" else { return nil }
            return .init(instance: instance, session: "\(attempt):\(session)")
        }
    }

    struct Snapshot: Decodable {
        let status: RecoveryPresentation.Status
        let counters: Counters?
    }

    struct Counters: Decodable {
        let unavailable: Bool?
        let bytes_up: Int64
        let bytes_down: Int64
        let tcp_total: Int64?
        let tcp_active: Int64?
        let tcp_failed: Int64?
        let udp_total: Int64?
        let udp_active: Int64?
        let udp_failed: Int64?
        let dns_queries: Int64?
        let dns_failed: Int64?
        let routed_proxy: Int64?
        let routed_direct: Int64?
        let routed_block: Int64?

        var traffic: ConnectionStatistics.Counters? {
            guard unavailable != true, bytes_up >= 0, bytes_down >= 0 else { return nil }
            return .init(bytesUp: bytes_up, bytesDown: bytes_down)
        }

        var details: SessionObservations.Details? {
            guard unavailable != true else { return nil }
            func count(_ value: Int64?) -> Int64? {
                guard let value, value >= 0 else { return nil }
                return value
            }
            let proxy = count(routed_proxy)
            let direct = count(routed_direct)
            let block = count(routed_block)
            var total: Int64?
            if let proxy, let direct, let block {
                let first = proxy.addingReportingOverflow(direct)
                let second = first.partialValue.addingReportingOverflow(block)
                if !first.overflow, !second.overflow { total = second.partialValue }
            }
            return .init(tcp: count(tcp_total), udp: count(udp_total), dns: count(dns_queries), routes: total,
                         tcpActive: count(tcp_active), tcpFailed: count(tcp_failed), udpActive: count(udp_active),
                         udpFailed: count(udp_failed), dnsFailed: count(dns_failed), routedProxy: proxy,
                         routedDirect: direct, routedBlock: block)
        }
    }
}

struct PacketTunnelRetryTarget: Equatable {
    let tunnel: TunnelIdentity
    let core: CoreAttempt
    let nextAttemptAt: String
    let deadline: Date

    func request() throws -> Data {
        struct Request: Encodable {
            let version = 1
            let command = "retry_now"
            let instance: String
            let session: String
            let attempt: Int
            let next_attempt_at: String
        }
        return try JSONEncoder().encode(Request(instance: core.instance, session: core.session,
                                                attempt: core.attempt, next_attempt_at: nextAttemptAt))
    }

    static func acceptsReply(_ data: Data?) -> Bool {
        struct Reply: Decodable {
            struct Result: Decodable { let accepted: Bool }
            let version: Int
            let result: Result?
            let error: String?
        }
        guard let data, let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return false }
        return reply.version == 1 && reply.error == nil && reply.result?.accepted == true
    }
}
