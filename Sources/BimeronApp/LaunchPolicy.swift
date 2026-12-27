import Foundation
import Observation

struct LaunchPreferences: Codable, Equatable {
    var autoConnect = false
    var profileID: UUID?
    var notifications = false

    enum Target: Equatable {
        case none, unavailable(UUID), available(UUID)
    }

    mutating func select(_ id: UUID, from eligible: Set<UUID>) {
        guard eligible.contains(id) else { return }
        profileID = id
    }

    /// The library supplies validated IDs, excluding Xray, IKEv2 and unusable groups.
    func target(in eligible: Set<UUID>) -> Target {
        guard let profileID else { return .none }
        return eligible.contains(profileID) ? .available(profileID) : .unavailable(profileID)
    }
}

/// Keep one instance per process alongside the shared VPN command owner.
@MainActor final class LaunchPolicy {
    enum Tunnel { case unknown, cleanlyDisconnected, occupied, cleanupRequired }
    private var pending: UUID?
    private var dispatched: UUID?

    init(_ preferences: LaunchPreferences) {
        pending = preferences.autoConnect ? preferences.profileID : nil
    }

    /// Call before manual commands, quit or a change to the launch target.
    func cancel() {
        pending = nil
        dispatched = nil
    }

    /// Check A02's current action and perform only .connect(_, nil) in the same actor turn.
    func commit(_ id: UUID, canConnectWithoutSwitching: (UUID) -> Bool, perform: (UUID) -> Void) {
        guard dispatched == id else { return }
        dispatched = nil
        if canConnectWithoutSwitching(id) { perform(id) }
    }

    /// Submit synchronously to the command owner, which must revalidate before starting.
    func evaluate(tunnel: Tunnel, eligible: Set<UUID>?, online: Bool, awake: Bool,
                  start: (UUID) -> Void) {
        guard let id = pending ?? dispatched else { return }
        if dispatched != nil {
            if tunnel != .cleanlyDisconnected || eligible?.contains(id) != true || !online || !awake {
                cancel()
            }
            return
        }
        switch tunnel {
        case .occupied, .cleanupRequired:
            cancel()
            return
        case .unknown, .cleanlyDisconnected:
            break
        }
        guard let eligible else { return }
        guard eligible.contains(id) else { return cancel() }
        guard tunnel == .cleanlyDisconnected, online, awake else { return }
        pending = nil
        dispatched = id
        start(id)
    }
}

enum LoginRegistration { case disabled, enabled, requiresApproval, notFound, unavailable }

enum VPNNotice: String {
    case connected, disconnected, recovering, failed
    var destination: Page { self == .failed ? .log : .profiles }
}

@MainActor @Observable final class LaunchServices {
    private(set) var login: LoginRegistration = .disabled
    private(set) var changingLogin = false
    private(set) var notifications = false
    private(set) var requestingNotifications = false
    private(set) var notificationsDenied = false
    enum LoginChangeFailure {
        case enable, disable

        func resolved(by registration: LoginRegistration) -> Bool {
            switch self {
            case .enable: registration == .enabled || registration == .requiresApproval
            case .disable: registration == .disabled
            }
        }
    }

    private(set) var loginChangeFailure: LoginChangeFailure?
    private var requestID = UUID()
    private struct Delivery: Hashable {
        let event: VPNNotice
        let session: CoreAttempt.Session
    }
    private var deliverySession: CoreAttempt.Session?
    private var currentAttempt: CoreAttempt?
    private var endedAttempt: CoreAttempt?
    private var delivered: Set<VPNNotice> = []

    func bind(_ attempt: CoreAttempt?) {
        if currentAttempt?.notificationSession != attempt?.notificationSession {
            cancelDeliveries()
        }
        if attempt != nil { endedAttempt = nil }
        else if let currentAttempt { endedAttempt = currentAttempt }
        currentAttempt = attempt
        if let session = attempt?.notificationSession, session != deliverySession {
            deliverySession = session
            delivered.removeAll()
        }
    }
    private var inFlight: [Delivery: Task<Bool, Never>] = [:]

    private func cancelDeliveries() {
        for delivery in inFlight.values { delivery.cancel() }
    }

    func readLogin(_ status: () -> LoginRegistration) {
        guard !changingLogin else { return }
        login = status()
        if loginChangeFailure?.resolved(by: login) == true { loginChangeFailure = nil }
    }

    /// Return the observed system state even if the change was denied.
    func setLogin(_ enabled: Bool, apply: (Bool) async -> LoginRegistration) async {
        guard !changingLogin else { return }
        changingLogin = true
        loginChangeFailure = nil
        login = await apply(enabled)
        let change: LoginChangeFailure = enabled ? .enable : .disable
        if !change.resolved(by: login) { loginChangeFailure = change }
        changingLogin = false
    }

    func readNotifications(_ enabled: Bool, status: () async -> Bool) async {
        guard !requestingNotifications else { return }
        let id = requestID
        let allowed = await status()
        if requestID == id, !requestingNotifications {
            notifications = enabled && allowed
            if !notifications { cancelDeliveries() }
            if enabled { notificationsDenied = !allowed }
            else if allowed { notificationsDenied = false }
        }
    }

    func setNotifications(_ enabled: Bool, authorize: () async -> Bool) async {
        let id = UUID()
        requestID = id
        notifications = false
        cancelDeliveries()
        notificationsDenied = false
        requestingNotifications = enabled
        guard enabled else { return }
        let allowed = await authorize()
        if requestID == id {
            requestingNotifications = false
            notifications = allowed
            notificationsDenied = !allowed
        }
    }

    /// Only fixed events cross the notification boundary. Retry details stay in the app.
    func post(_ event: VPNNotice, attempt: CoreAttempt, endingSession: Bool = false,
              deliver: @escaping (VPNNotice) async -> Bool) async {
        let key = Delivery(event: event, session: attempt.notificationSession)
        let matchesBinding = endingSession
            ? currentAttempt == nil && endedAttempt == attempt && (event == .disconnected || event == .failed)
            : currentAttempt == attempt
        guard notifications, matchesBinding, !delivered.contains(event), inFlight[key] == nil else { return }
        let delivery = Task {
            guard !Task.isCancelled else { return false }
            return await deliver(event)
        }
        inFlight[key] = delivery
        defer { inFlight.removeValue(forKey: key) }
        if await delivery.value, !delivery.isCancelled, deliverySession == key.session {
            delivered.insert(event)
        }
    }

    static func open(_ identifier: String, show: (Page) -> Void) {
        guard let event = VPNNotice(rawValue: identifier) else { return }
        show(event.destination)
    }
}

/// A projection of one Core response. Never carry fields across responses.
struct VPNRecoveryFacts: Equatable {
    let state: String
    let reason: String?
    let attempt: Int?
    let waitSeconds: Int?
    fileprivate(set) var canRetryNow: Bool

    init(state: String, reason: String? = nil, attempt: Int? = nil,
         waitSeconds: Int? = nil, canRetryNow: Bool = false) {
        self.state = state
        self.reason = reason
        self.attempt = attempt.flatMap { $0 > 0 ? $0 : nil }
        self.waitSeconds = waitSeconds.flatMap { $0 >= 0 ? $0 : nil }
        self.canRetryNow = canRetryNow
    }
}

struct CoreAttempt: Hashable, Codable, Sendable {
    let instance: String
    let session: String
    let attempt: Int

    struct Session: Hashable {
        let instance: String
        let session: String
    }

    var notificationSession: Session { Session(instance: instance, session: session) }
}

/// Only the command owner may bind a new session. Stop invalidates queued replies.
@MainActor @Observable final class RecoveryPresentation {
    struct Reply {
        let identity: CoreAttempt
        let status: Status
        let advertisesRetry: Bool

        init?(identity: CoreAttempt, status: Status, advertisesRetry: Bool) {
            guard !identity.instance.isEmpty, !identity.session.isEmpty, identity.attempt >= 0,
                  status.Attempt == identity.attempt, let session = status.Session,
                  session.id == identity.session, session.mode == "vpn" else { return nil }
            switch status.State {
            case "connected", "reconnecting":
                guard session.active == true else { return nil }
            case "failed":
                // Core can report failure after teardown or while holding the run open.
                guard session.active != nil else { return nil }
            default:
                return nil
            }
            self.identity = identity
            self.status = status
            self.advertisesRetry = advertisesRetry
        }

        var deadline: Date? {
            status.NextAttemptAt.flatMap {
                try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: $0.contains(".")))
            }
        }

        func retryBackoff(at now: Date) -> (nextAttemptAt: String, deadline: Date)? {
            guard advertisesRetry, status.State == "reconnecting", status.ReconnectPhase == "waiting",
                  let nextAttemptAt = status.NextAttemptAt, let deadline, deadline > now else { return nil }
            return (nextAttemptAt, deadline)
        }
    }

    struct Status: Decodable {
        struct SessionInfo: Decodable {
            let id: String
            let active: Bool?
            let mode: String?
            let server_tcp: String?
            let server_udp: String?
        }
        let State: String
        let Attempt: Int?
        let Session: SessionInfo?
        let ErrorStage: String?
        let ReconnectAttempt: Int?
        let ReconnectPhase: String?
        let NextAttemptAt: String?
    }

    private var owner: CoreAttempt?
    private(set) var facts: VPNRecoveryFacts?
    private var deadline: Date?
    private var nextAttemptAt: String?
    private var requestedDeadline: String?
    private var binding = UUID()

    struct RetryAction: Equatable, Sendable {
        let identity: CoreAttempt
        let deadline: Date
        let nextAttemptAt: String
        fileprivate let binding: UUID
    }

    var retryAction: RetryAction? {
        guard facts?.canRetryNow == true, let owner, let deadline, let nextAttemptAt else { return nil }
        return RetryAction(identity: owner, deadline: deadline, nextAttemptAt: nextAttemptAt, binding: binding)
    }

    func bind(_ attempt: CoreAttempt?) {
        guard owner != attempt else { return }
        requestedDeadline = nil
        binding = UUID()
        owner = attempt
        facts = nil
        deadline = nil
        nextAttemptAt = nil
    }

    func update(_ reply: Reply, now: Date, supportsRetry: Bool = false) {
        guard owner == reply.identity else { return }
        let status = reply.status
        nextAttemptAt = status.NextAttemptAt
        deadline = reply.deadline
        let backoff = reply.retryBackoff(at: now)
        let wait = deadline.map { Int(ceil($0.timeIntervalSince(now))) }
        facts = VPNRecoveryFacts(state: status.State, reason: status.ErrorStage,
                                 attempt: status.ReconnectAttempt, waitSeconds: wait,
                                 canRetryNow: supportsRetry && backoff != nil
                                     && backoff?.nextAttemptAt != requestedDeadline)
    }

    func retryNow(_ displayed: RetryAction, at now: Date, available: Bool = true, send: (RetryAction) -> Void) {
        guard available, displayed == retryAction, displayed.deadline > now else { return }
        requestedDeadline = displayed.nextAttemptAt
        self.deadline = nil
        facts?.canRetryNow = false
        send(displayed)
    }
}
