import Foundation

public enum SSHAuthError: Error, Equatable, Sendable {
    case invalidScope, invalidChallenge, staleChallenge, invalidAnswers, requestTooLarge
    case runtimeSendingDisabled, presentationUnavailable, replyDeliveryFailed
}

public struct SSHAuthScope: Hashable, Sendable {
    public let attempt: UUID
    public let instance: String
    public let session: String

    public init(attempt: UUID, instance: String, session: String) throws {
        guard !instance.isEmpty, !session.isEmpty else { throw SSHAuthError.invalidScope }
        self.attempt = attempt
        self.instance = instance
        self.session = session
    }
}

/// A typed boundary for an already authenticated, correlated control response.
/// Decode JSON strictly in the control adapter; render prompts as untrusted plain text.
public struct SSHAuthChallenge: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Kind: String, Sendable, CaseIterable {
        case keyPassphrase = "key_passphrase"
        case password
        case keyboardInteractive = "keyboard_interactive"
    }

    public let id: String
    public let kind: Kind
    public let prompts: [String]
    public let echo: [Bool]

    static func validID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public init(id: String, kind: String, prompts: [String], echo: [Bool]) throws {
        guard Self.validID(id),
              let kind = Kind(rawValue: kind), (1...8).contains(prompts.count),
              prompts.count == echo.count, prompts.allSatisfy({ $0.utf8.count <= 256 }) else {
            throw SSHAuthError.invalidChallenge
        }
        self.id = id
        self.kind = kind
        self.prompts = prompts
        self.echo = echo
    }

    public func allowsEcho(at index: Int) -> Bool {
        kind == .keyboardInteractive && echo.indices.contains(index) && echo[index]
    }

    public var description: String { "SSHAuthChallenge(kind: \(kind.rawValue), prompts: \(prompts.count), content: <redacted>)" }
    public var debugDescription: String { description }
}

/// Local presentation state only. This type cannot encode or send an RPC.
public struct SSHAuthState: Sendable, CustomDebugStringConvertible {
    public let scope: SSHAuthScope
    private var pending: ProviderPrompt?
    public var challenge: SSHAuthChallenge? {
        guard case .ssh(let question) = pending else { return nil }
        return question
    }

    public var redirectRequest: SSConfRequest? {
        guard case .redirect(let redirect) = pending, let deadline else { return nil }
        return SSConfRequest(scope: scope, redirect: redirect, deadline: deadline)
    }
    public private(set) var deadline: Date?
    private var retiredIDs: Set<String> = []
    private var cancelled = false

    public init(scope: SSHAuthScope) { self.scope = scope }

    /// The caller must supply the current local scope, not one copied from a stale poll.
    /// Core starts its timer before polling; this local ceiling is not proof of validity.
    public mutating func observe(
        _ incoming: SSHAuthChallenge?, version: Int, currentScope: SSHAuthScope,
        responseInstance: String, responseSession: String?, now: Date
    ) throws {
        expire(now: now)
        guard !cancelled, currentScope == scope, responseInstance == scope.instance,
              responseSession == scope.session, version == 1 else {
            cancel()
            throw SSHAuthError.staleChallenge
        }
        try replace(incoming.map(ProviderPrompt.ssh), deadline: now.addingTimeInterval(120))
    }

    /// Use the start of the poll as a conservative baseline for Core's remaining time.
    public mutating func observeProvider(
        _ incoming: ProviderPrompt?, responseScope: SSHAuthScope, currentScope: SSHAuthScope,
        remainingMS: Int64, pollStarted: Date, now: Date, guiAvailable: Bool
    ) throws {
        expire(now: now)
        guard !cancelled, responseScope == scope, currentScope == scope, pollStarted <= now else {
            cancel()
            throw SSHAuthError.staleChallenge
        }
        guard let incoming else { retire(); return }
        guard guiAvailable else {
            cancel()
            throw SSHAuthError.presentationUnavailable
        }
        let limit = pollStarted.addingTimeInterval(Double(min(remainingMS, 120_000)) / 1000)
        guard remainingMS > 0, limit > now else {
            cancel()
            throw SSHAuthError.staleChallenge
        }
        try replace(incoming, deadline: limit)
    }

    private mutating func replace(_ incoming: ProviderPrompt?, deadline limit: Date) throws {
        guard let incoming else { retire(); return }
        if let pending, pending.id == incoming.id {
            guard pending == incoming else {
                retire()
                throw SSHAuthError.invalidChallenge
            }
            deadline = min(deadline ?? limit, limit)
            return
        }
        retire()
        guard !retiredIDs.contains(incoming.id) else { throw SSHAuthError.staleChallenge }
        pending = incoming
        deadline = limit
    }

    /// The caller can only approve the exact displayed hop. Refusal ends this attempt.
    public mutating func decide(
        _ request: SSConfRequest, approve: Bool, currentScope: SSHAuthScope, now: Date
    ) throws -> SSConfRedirect? {
        expire(now: now)
        guard currentScope == scope else { cancel(); throw SSHAuthError.staleChallenge }
        guard request.scope == scope, redirectRequest?.redirect == request.redirect else {
            throw SSHAuthError.staleChallenge
        }
        guard approve else { cancel(); return nil }
        retire()
        return request.redirect
    }

    public mutating func expire(now: Date) {
        if let deadline, now >= deadline { retire() }
    }

    /// Dismiss locally. Core has no auth_cancel command; session stop belongs to its owner.
    public mutating func cancel() { retire(); cancelled = true }

    /// Checks transient input without storing it or producing an encoded request.
    public mutating func validateAnswers(
        _ answers: [String], challengeID: String, currentScope: SSHAuthScope, now: Date
    ) throws {
        expire(now: now)
        guard currentScope == scope else { cancel(); throw SSHAuthError.staleChallenge }
        guard !cancelled, let challenge, challenge.id == challengeID else { throw SSHAuthError.staleChallenge }
        guard answers.count == challenge.prompts.count,
              answers.allSatisfy({ $0.utf8.count <= 1024 }) else { throw SSHAuthError.invalidAnswers }
        // Count a conservative v1 envelope including newline; never construct a sendable RPC.
        let fixedBytes = 100 // version, command, challenge_id (32 bytes), answers, punctuation, newline
        let size = fixedBytes + answers.reduce(0) { $0 + Self.jsonStringUpperBound($1) + 1 }
        guard size <= 16 * 1024 else { throw SSHAuthError.requestTooLarge }
    }

    /// The owner must stop this attempt if the window closes or cannot present.
    public mutating func requestForPresentation(guiAvailable: Bool, now: Date) throws -> SSHAuthRequest? {
        expire(now: now)
        guard let challenge, let deadline else { return nil }
        guard guiAvailable else {
            cancel()
            throw SSHAuthError.presentationUnavailable
        }
        return SSHAuthRequest(scope: scope, challenge: challenge, deadline: deadline)
    }

    /// A disappearing sheet can belong to a previous session or prompt.
    public mutating func cancelIfPending(_ request: SSHAuthRequest) -> Bool {
        guard matches(request) else { return false }
        cancel()
        return true
    }

    private func matches(_ request: SSHAuthRequest) -> Bool {
        request.scope == scope && request.challenge == challenge
    }

    /// Consume before handing control to the owner, even if delivery later fails.
    public mutating func consume(
        _ request: SSHAuthRequest, answers: [String], currentScope: SSHAuthScope, now: Date
    ) throws {
        guard matches(request) else {
            throw SSHAuthError.staleChallenge
        }
        try validateAnswers(answers, challengeID: request.challenge.id, currentScope: currentScope, now: now)
        retire()
    }

    /// Internal for mailbox fixtures until the provider channel is verified.
    /// Acceptance means delivery only. The connection owner reports the SSH result.
    mutating func submitToMailbox(
        _ request: SSHAuthRequest, answers: [String], currentScope: SSHAuthScope, now: Date,
        deliver: (SSHAuthScope, String, [String]) -> Bool
    ) throws {
        try consumeMailboxReply(request, answers: answers, currentScope: currentScope, now: now)
        guard deliver(scope, request.challenge.id, answers) else {
            cancel()
            throw SSHAuthError.replyDeliveryFailed
        }
    }

    package mutating func consumeMailboxReply(
        _ request: SSHAuthRequest, answers: [String], currentScope: SSHAuthScope, now: Date
    ) throws {
        try validateAnswers(answers, challengeID: request.challenge.id, currentScope: currentScope, now: now)
        guard matches(request) else { throw SSHAuthError.staleChallenge }
        // Reserve punctuation and field names, plus the UUID and challenge ID.
        let fields = [scope.instance, scope.session, scope.attempt.uuidString, request.challenge.id] + answers
        let bytes = fields.reduce(128) { $0 + Self.jsonStringUpperBound($1) + 1 }
        guard bytes <= 16 * 1024 else { throw SSHAuthError.requestTooLarge }
        retire()
    }

    /// Unconditional until Core supports binding auth_reply to instance AND session.
    public func requireRuntimeSending() throws { throw SSHAuthError.runtimeSendingDisabled }

    public var debugDescription: String { "SSHAuthState(pending: \(pending != nil), cancelled: \(cancelled), content: <redacted>)" }

    private mutating func retire() {
        if let pending { retiredIDs.insert(pending.id) }
        pending = nil
        deadline = nil
    }

    private static func jsonStringUpperBound(_ value: String) -> Int {
        value.unicodeScalars.reduce(2) { count, scalar in
            switch scalar.value {
            case 0...31, 0x3C, 0x3E, 0x26, 0x2028, 0x2029: return count + 6
            case 0x22, 0x5C, 0x2F: return count + 2
            default: return count + scalar.utf8.count
            }
        }
    }
}

public struct SSHAuthRequest: Identifiable, Sendable, CustomDebugStringConvertible {
    public struct ID: Hashable, Sendable {
        fileprivate let scope: SSHAuthScope
        package let challengeID: String
    }

    public let scope: SSHAuthScope
    public let challenge: SSHAuthChallenge
    public let deadline: Date
    public var id: ID { ID(scope: scope, challengeID: challenge.id) }
    public var debugDescription: String { "SSHAuthRequest(<redacted>)" }
}
