import BimeronSSHAuth
import Foundation
import NetworkExtension
import SwiftUI

extension View {
    @MainActor @ViewBuilder
    func providerPromptSheets(_ channel: ProviderPromptChannel?, language: String) -> some View {
        if let channel {
            providerPromptPresentationSheets(channel.presentation, language: language)
                .task(id: ObjectIdentifier(channel)) {
                    do {
                        while !Task.isCancelled, !channel.isClosed {
                            try await channel.poll(guiAvailable: true)
                            guard !channel.isClosed else { return }
                            try await Task.sleep(for: .milliseconds(500))
                        }
                    } catch { channel.close() }
                }
                .onDisappear { channel.close() }
        } else {
            self
        }
    }
}

/// A provider exchange whose owner and attempt are verified outside the message body.
@MainActor
final class ProviderPromptChannel {
    static let runtimeEnabled = false

    enum Command: String { case pending = "prompt_pending", reply = "prompt_reply", cancel = "prompt_cancel" }
    enum Failure: Error, Equatable { case unavailable, oversized }
    typealias Exchange = (Data) async throws -> Data?

    private let scope: SSHAuthScope
    private let isCurrentOwner: () -> Bool
    private let canCancelOwnedAttempt: () -> Bool
    private let exchange: Exchange
    private var busy = false
    private var queuedReply: (frame: Data, revision: UUID, ssh: Bool)?
    private(set) var isClosed = false

    private lazy var wire = ProviderPromptWire(scope: scope, read: { throw Failure.unavailable },
        send: { [weak self] in self?.queueReply($0) ?? false },
        cancel: { [weak self] in self?.close() })
    private(set) lazy var presentation = wire.makePresentation()

    struct OwnerProof: Equatable {
        let sessionID: ObjectIdentifier
        let scope: SSHAuthScope
    }

    /// The caller supplies verified provider ownership and pre-connection delivery.
    /// Session status and a successful message alone do not establish this proof.
    static func runtime(scope: SSHAuthScope, session: NETunnelProviderSession,
                        canPoll: @escaping () -> Bool,
                        confirmedOwner: @escaping () -> OwnerProof?) -> ProviderPromptChannel? {
        let expected = OwnerProof(sessionID: ObjectIdentifier(session), scope: scope)
        func authorized() -> Bool {
            permitsRuntime(enabled: runtimeEnabled, expected: expected, confirmed: confirmedOwner)
        }
        guard canPoll(), authorized() else { return nil }
        return ProviderPromptChannel(scope: scope, isCurrentOwner: { canPoll() && authorized() },
                                     canCancelOwnedAttempt: authorized, exchange: { frame in
            return try await send(frame, to: session)
        })
    }

    static func permitsRuntime(enabled: Bool, expected: OwnerProof, confirmed: () -> OwnerProof?) -> Bool {
        enabled && confirmed() == expected
    }

    private static func send(_ frame: Data, to session: NETunnelProviderSession) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            var finished = false
            let timeout = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                guard !finished else { return }
                finished = true
                continuation.resume(throwing: Failure.unavailable)
            }
            do {
                try session.sendProviderMessage(frame) { data in
                    Task { @MainActor in
                        guard !finished else { return }
                        finished = true
                        timeout.cancel()
                        continuation.resume(returning: data)
                    }
                }
            } catch {
                finished = true
                timeout.cancel()
                continuation.resume(throwing: Failure.unavailable)
            }
        }
    }

    /// The injection is used with isolated in-memory exchanges.
    init(scope: SSHAuthScope, isCurrentOwner: @escaping () -> Bool,
         canCancelOwnedAttempt: (() -> Bool)? = nil, exchange: @escaping Exchange) {
        self.scope = scope
        self.isCurrentOwner = isCurrentOwner
        self.canCancelOwnedAttempt = canCancelOwnedAttempt ?? isCurrentOwner
        self.exchange = exchange
    }

    func poll(guiAvailable: Bool) async throws {
        guard !busy, !isClosed else { return }
        guard guiAvailable, isCurrentOwner() else {
            close()
            throw Failure.unavailable
        }
        let started = Date.now
        let revision = presentation.presentationRevision
        busy = true
        defer {
            busy = false
            dispatchQueuedReply()
        }
        do {
            try Task.checkCancellation()
            let frame = try scopeFrame(.pending)
            let data = try await request(frame)
            try Task.checkCancellation()
            // The snapshot may still contain the challenge consumed by the queued reply.
            guard !isClosed, queuedReply == nil, presentation.presentationRevision == revision else { return }
            let snapshot = try wire.decode(data)
            try presentation.observe(snapshot?.prompt, scope: scope, remainingMS: snapshot?.remainingMS ?? 0,
                                     pollStarted: started, now: .now, guiAvailable: true)
        } catch {
            if !Task.isCancelled, !(error is CancellationError), !isClosed, queuedReply != nil, isCurrentOwner() {
                // A failed read does not invalidate a reply already accepted from this owner.
                return
            }
            if Task.isCancelled || error is CancellationError || presentation.presentationRevision == revision {
                close()
            }
            throw error
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        queuedReply = nil
        guard presentation.invalidateScope(scope), canCancelOwnedAttempt(),
              let frame = try? scopeFrame(.cancel) else { return }
        let canCancelOwnedAttempt = self.canCancelOwnedAttempt
        let exchange = self.exchange
        Task { @MainActor in
            guard canCancelOwnedAttempt() else { return }
            _ = try? await exchange(frame)
        }
    }

    private func queueReply(_ body: Data) -> Bool {
        guard queuedReply == nil, !isClosed, isCurrentOwner(),
              let frame = try? Self.frame(.reply, body: body) else { return false }
        let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        queuedReply = (frame, presentation.presentationRevision, fields?["Answers"] != nil)
        dispatchQueuedReply()
        return true
    }

    private func dispatchQueuedReply() {
        guard !busy, let item = queuedReply else { return }
        queuedReply = nil
        busy = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                busy = false
                dispatchQueuedReply()
            }
            guard !isClosed, presentation.presentationRevision == item.revision else { return }
            let reply = try? await request(item.frame)
            guard !isClosed, reply != Data("true".utf8),
                  presentation.reportWireDeliveryFailure(scope: scope, revision: item.revision, ssh: item.ssh)
            else { return }
            close()
        }
    }

    private func request(_ frame: Data) async throws -> Data {
        guard isCurrentOwner(), let response = try await exchange(frame), isCurrentOwner() else {
            throw Failure.unavailable
        }
        return response
    }

    private func scopeFrame(_ command: Command) throws -> Data {
        let body = try JSONEncoder().encode(["Instance": scope.instance, "Session": scope.session,
                                             "Attempt": scope.attempt.uuidString])
        return try Self.frame(command, body: body)
    }

    static func frame(_ command: Command, body: Data) throws -> Data {
        var frame = Data((command.rawValue + "\n").utf8)
        guard body.count <= 4096 - frame.count else { throw Failure.oversized }
        frame.append(body)
        return frame
    }
}
