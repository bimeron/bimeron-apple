import BimeronStatistics
import Foundation

/// Provider observations are valid only for a confirmed connection attempt.
struct SessionObservations {
    struct Details: Equatable {
        let tcp: Int64?
        let udp: Int64?
        let dns: Int64?
        let routes: Int64?
        var tcpActive: Int64?
        var tcpFailed: Int64?
        var udpActive: Int64?
        var udpFailed: Int64?
        var dnsFailed: Int64?
        var routedProxy: Int64?
        var routedDirect: Int64?
        var routedBlock: Int64?
    }

    private(set) var statistics = ConnectionStatistics(staleAfter: .seconds(10), historyLimit: 60, eventLimit: 0)
    private(set) var details: Details?
    private(set) var latency = EndpointLatency()
    private var lastObservation: Duration?
    private var sequence: UInt64 = 0

    mutating func observe(identity: ConnectionStatistics.Identity?, counters: ConnectionStatistics.Counters?,
                          details: Details?, endpoint: String?, at now: Duration) -> EndpointLatency.Request? {
        guard now >= .zero, lastObservation.map({ now > $0 }) ?? true else { return nil }
        lastObservation = now
        guard let identity, !identity.instance.isEmpty, !identity.session.isEmpty else {
            statistics.loseIPC()
            self.details = nil
            return latency.poll(nil, at: now)
        }
        if statistics.token?.identity != identity { statistics.confirm(identity) }
        guard let token = statistics.token else { return nil }
        sequence += 1
        guard statistics.observe(token: token, sequence: sequence, at: now, status: .connected,
                                 counters: counters) else { return nil }
        self.details = details
        return latency.poll(endpoint.map { .init(token: token, endpoint: $0) }, at: now)
    }

    mutating func refreshLatency(at now: Duration) -> EndpointLatency.Request? {
        latency.refresh(at: now)
    }

    mutating func complete(_ request: EndpointLatency.Request, latency value: Duration?, at now: Duration) {
        latency.complete(request, latency: value, at: now)
    }
}
