import Foundation

/// One scheduler shared by all presentations. Times use the caller's monotonic origin.
public struct EndpointLatency: Sendable {
    public struct Binding: Equatable, Sendable {
        public let token: ConnectionStatistics.Token
        public let endpoint: String

        public init(token: ConnectionStatistics.Token, endpoint: String) {
            self.token = token
            self.endpoint = endpoint
        }
    }

    public struct Request: Equatable, Sendable {
        public let binding: Binding
        fileprivate let id = UUID()
        fileprivate let started: Duration
    }

    public enum State: Equatable, Sendable {
        case unavailable, pending, measured(Duration)
    }

    public private(set) var state: State = .unavailable
    private var binding: Binding?
    private var pending: Request?
    private var next: Duration = .zero
    private let timeout: Duration

    public init(timeout: Duration = .seconds(5)) {
        precondition(timeout > .zero && timeout < .seconds(30))
        self.timeout = timeout
    }

    /// Pass nil when disconnected or when the provider cannot probe the active endpoint.
    public mutating func poll(_ active: Binding?, at now: Duration, manual: Bool = false) -> Request? {
        if binding != active {
            binding = active
            pending = nil
            state = .unavailable
            next = now
        }
        guard let active, !active.endpoint.isEmpty else { return nil }
        if let pending {
            guard now - pending.started >= timeout else { return nil }
            self.pending = nil
            state = .unavailable
        }
        guard manual || now >= next else { return nil }
        let request = Request(binding: active, started: now)
        pending = request
        next = now + .seconds(30)
        state = .pending
        return request
    }

    public mutating func refresh(at now: Duration) -> Request? {
        poll(binding, at: now, manual: true)
    }

    public mutating func complete(_ request: Request, latency: Duration?, at now: Duration) {
        guard pending == request, now >= request.started else { return }
        pending = nil
        guard now - request.started < timeout, let latency, latency >= .zero, latency < timeout else {
            state = .unavailable
            return
        }
        state = .measured(latency)
    }
}
