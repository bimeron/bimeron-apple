#if DEBUG
import BimeronSSHAuth
import Foundation
import Testing
@testable import BimeronApp

@MainActor
struct ProviderPromptChannelTests {
    private func testScope() throws -> SSHAuthScope {
        let attempt = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        return try SSHAuthScope(attempt: attempt, instance: "fixture", session: "one")
    }

    @Test func disabledRuntimeAndFramedLimit() throws {
        let scope = try testScope()
        let session = NSObject()
        let otherSession = NSObject()
        let expected = ProviderPromptChannel.OwnerProof(sessionID: ObjectIdentifier(session), scope: scope)
        let foreign = ProviderPromptChannel.OwnerProof(sessionID: ObjectIdentifier(otherSession), scope: scope)
        #expect(!ProviderPromptChannel.permitsRuntime(enabled: ProviderPromptChannel.runtimeEnabled,
                                                       expected: expected) { expected })
        #expect(!ProviderPromptChannel.permitsRuntime(enabled: true, expected: expected) { nil })
        #expect(!ProviderPromptChannel.permitsRuntime(enabled: true, expected: expected) { foreign })
        #expect(ProviderPromptChannel.permitsRuntime(enabled: true, expected: expected) { expected })
        let prefix = Data("prompt_reply\n".utf8)
        let allowed = Data(repeating: 0x20, count: 4096 - prefix.count)
        let frame = try ProviderPromptChannel.frame(.reply, body: allowed)
        #expect(frame.count == 4096)
        #expect(frame.starts(with: prefix))
        #expect(throws: ProviderPromptChannel.Failure.oversized) {
            _ = try ProviderPromptChannel.frame(.reply, body: allowed + Data([0x20]))
        }
    }

    @Test(.timeLimit(.minutes(1))) func consentProducesExactPairAndOwnerLossSuppressesReply() async throws {
        let scope = try testScope()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let pending = try Data(contentsOf: root.appending(path: "fixtures/provider-prompt-wire/ssconf-pending.json"))
        for ownerLost in [false, true] {
            var owner = true
            var delivered: CheckedContinuation<Data, Never>?
            let channel = ProviderPromptChannel(scope: scope, isCurrentOwner: { owner }, exchange: { data in
                if data.starts(with: Data("prompt_pending\n".utf8)) { return pending }
                if let continuation = delivered {
                    delivered = nil
                    continuation.resume(returning: data)
                } else {
                    Issue.record("Unexpected request")
                }
                return Data("true".utf8)
            })
            try await channel.poll(guiAvailable: true)
            let item = try #require(channel.presentation.pending)
            guard case .redirect(let request) = item else { Issue.record("Missing consent"); continue }
            if ownerLost {
                owner = false
                channel.presentation.approve(request, now: .now)
                #expect(channel.presentation.consentDeliveryFailed)
                #expect(channel.presentation.pending == nil)
            } else {
                let frame = await withCheckedContinuation { continuation in
                    delivered = continuation
                    channel.presentation.approve(request, now: .now)
                }
                let prefix = Data("prompt_reply\n".utf8)
                #expect(frame.starts(with: prefix))
                let object = try JSONSerialization.jsonObject(with: Data(frame.dropFirst(prefix.count)))
                let reply = try #require(object as? [String: Any])
                #expect(reply["ID"] as? String == request.redirect.id)
                #expect(reply["Approve"] as? [String: String] ==
                    ["From": request.redirect.from, "To": request.redirect.to])
            }
        }
    }

    @Test func lostOwnerDuringPollCannotPublishPrompt() async throws {
        var owner = true
        var calls = 0
        let channel = ProviderPromptChannel(scope: try testScope(), isCurrentOwner: { owner }, exchange: { _ in
            calls += 1
            owner = false
            return Data("null".utf8)
        })
        await #expect(throws: ProviderPromptChannel.Failure.unavailable) {
            try await channel.poll(guiAvailable: true)
        }
        #expect(channel.presentation.pending == nil)
        #expect(calls == 1)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func answerWaitsForOutstandingPoll(pollFails: Bool) async throws {
        let scope = try testScope()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let pending = try Data(contentsOf: root.appending(path: "fixtures/provider-prompt-wire/ssh-pending.json"))
        var pollCount = 0
        var replies = 0
        var onPoll: () -> Void = {}
        var onReply: (Data) -> Void = { _ in Issue.record("Reply dispatched before poll completed") }
        let channel = ProviderPromptChannel(scope: scope, isCurrentOwner: { true }, exchange: { frame in
            if frame.starts(with: Data("prompt_pending\n".utf8)) {
                pollCount += 1
                if pollCount == 2 {
                    onPoll()
                    if pollFails { throw ProviderPromptChannel.Failure.unavailable }
                }
                return pollCount > 2 ? Data("null".utf8) : pending
            }
            replies += 1
            if replies == 1 { onReply(frame) }
            else { Issue.record("Reply dispatched more than once") }
            return Data("true".utf8)
        })
        try await channel.poll(guiAvailable: true)
        let item = try #require(channel.presentation.pending)
        guard case .ssh(let request) = item else { Issue.record("Missing SSH prompt"); return }
        onPoll = {
            do {
                try channel.presentation.submit(request, answers: ["a", "b", "c", "d"], now: .now)
            } catch { Issue.record(error) }
        }
        defer { onPoll = {} }
        let frame = try await withCheckedThrowingContinuation { continuation in
            onReply = { continuation.resume(returning: $0) }
            Task {
                do { try await channel.poll(guiAvailable: true) }
                catch { continuation.resume(throwing: error) }
            }
        }
        #expect(frame.starts(with: Data("prompt_reply\n".utf8)))
        #expect(channel.presentation.pending == nil)
        #expect(channel.presentation.sshErrorCode == nil)
        #expect(!channel.isClosed)
        try await channel.poll(guiAvailable: true)
        #expect(replies == 1)
    }

    @Test(.timeLimit(.minutes(1))) func closeCancelsOwnedAttemptOnce() async throws {
        let scope = try testScope()
        var delivered: CheckedContinuation<Data, Never>?
        var channel: ProviderPromptChannel? = ProviderPromptChannel(scope: scope, isCurrentOwner: { true }, exchange: { data in
            let continuation = delivered
            delivered = nil
            if let continuation { continuation.resume(returning: data) }
            else { Issue.record("Repeated cancel") }
            return Data("true".utf8)
        })
        weak var released = channel
        let frame = await withCheckedContinuation { continuation in
            delivered = continuation
            channel?.close()
            channel?.close()
            channel = nil
        }
        #expect(released == nil)
        let prefix = Data("prompt_cancel\n".utf8)
        #expect(frame.starts(with: prefix))
        let object = try JSONSerialization.jsonObject(with: Data(frame.dropFirst(prefix.count)))
        let body = try #require(object as? [String: String])
        #expect(body == ["Instance": scope.instance, "Session": scope.session, "Attempt": scope.attempt.uuidString])
    }
    @Test(.timeLimit(.minutes(1))) func localPollingRevocationStillCancelsVerifiedOwner() async throws {
        let scope = try testScope()
        var delivered: CheckedContinuation<Data, Never>?
        let channel = ProviderPromptChannel(scope: scope, isCurrentOwner: { false },
                                            canCancelOwnedAttempt: { true }, exchange: { data in
            delivered?.resume(returning: data)
            delivered = nil
            return Data("true".utf8)
        })
        let frame = await withCheckedContinuation { continuation in
            delivered = continuation
            channel.close()
        }
        #expect(frame.starts(with: Data("prompt_cancel\n".utf8)))
    }

    @Test(.timeLimit(.minutes(1))) func queuedCancelRechecksOwnerBeforeSending() async throws {
        var owner = true
        var rechecked: CheckedContinuation<Void, Never>?
        let channel = ProviderPromptChannel(scope: try testScope(), isCurrentOwner: {
            if !owner {
                rechecked?.resume()
                rechecked = nil
            }
            return owner
        }, exchange: { _ in
            Issue.record("Cancel reached a replacement owner")
            return nil
        })
        await withCheckedContinuation { continuation in
            rechecked = continuation
            channel.close()
            owner = false
        }
    }
}
#endif
