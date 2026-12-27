#if DEBUG
import BimeronSSHAuth
import Foundation
import Testing
@testable import BimeronApp

@MainActor
struct ProviderPromptWireTests {
    private let time = Date(timeIntervalSince1970: 1000)
    private let id = String(repeating: "a", count: 32)

    @Test(arguments: ["ssh", "approve", "decline"])
    func roundTripsCorrelatedFixtureReply(action: String) throws {
        let scope = try SSHAuthScope(attempt: UUID(), instance: "fixture", session: "one")
        let bytes = try snapshot(scope, ssh: action == "ssh")
        var replies: [Data] = []
        let client = ProviderPromptWire(scope: scope, read: { bytes }, send: {
            replies.append($0)
            return true
        }, cancel: { Issue.record("Unexpected fixture cancellation") })
        let flow = client.makePresentation()

        try client.poll(flow, guiAvailable: true, now: { time })
        #expect(replies.isEmpty)
        let item = try #require(flow.pending)
        switch item {
        case .ssh(let request):
            try flow.submit(request, answers: ["synthetic-answer"], now: time)
        case .redirect(let request):
            if action == "approve" { flow.approve(request, now: time) }
            else { flow.windowClosed() }
        }

        #expect(flow.pending == nil)
        #expect(replies.count == 1)
        let data = try #require(replies.first)
        let decoded = try JSONSerialization.jsonObject(with: data)
        let reply = try #require(decoded as? [String: Any])
        #expect(reply["Instance"] as? String == scope.instance)
        #expect(reply["Session"] as? String == scope.session)
        #expect(reply["Attempt"] as? String == scope.attempt.uuidString)
        #expect(reply["ID"] as? String == id)
        #expect(reply["Owner"] == nil)
        switch action {
        case "ssh":
            #expect(reply["Answers"] as? [String] == ["synthetic-answer"])
            #expect(reply["Approve"] == nil && reply["Decline"] == nil)
        case "approve":
            #expect(reply["Approve"] as? [String: String] ==
                    ["From": "https://a.example.invalid", "To": "https://b.example.invalid"])
            #expect(reply["Answers"] == nil && reply["Decline"] == nil)
        default:
            #expect(reply["Decline"] as? Bool == true)
            #expect(reply["Answers"] == nil && reply["Approve"] == nil)
        }
    }

    @Test(arguments: [false, true])
    func foreignOrUnpresentableSnapshotCancelsWithoutReply(foreign: Bool) throws {
        let scope = try SSHAuthScope(attempt: UUID(), instance: "fixture", session: "one")
        let other = try SSHAuthScope(attempt: UUID(), instance: scope.instance, session: scope.session)
        let bytes = try snapshot(foreign ? other : scope, ssh: true)
        var cancels = 0
        let client = ProviderPromptWire(scope: scope, read: { bytes }, send: { _ in
            Issue.record("Invalid snapshot reached reply transport")
            return false
        }, cancel: { cancels += 1 })
        let flow = client.makePresentation()
        #expect(throws: (any Error).self) {
            try client.poll(flow, guiAvailable: foreign, now: { time })
        }
        #expect(flow.pending == nil)
        #expect(cancels == 1)
    }

    @Test(arguments: [4096, 4097])
    func sharedSSHReplyEnforcesSerializedLimit(byteCount: Int) throws {
        let pending = try fixture("ssh-pending")
        let expected = try fixture("ssh-reply-\(byteCount)")
        #expect(expected.count == byteCount)
        let answers = try #require(object(expected)["Answers"] as? [String])
        let scope = try fixtureScope()
        var replies: [Data] = []
        var cancels = 0
        let client = ProviderPromptWire(scope: scope, read: { pending }, send: {
            replies.append($0)
            return true
        }, cancel: { cancels += 1 })
        let flow = client.makePresentation()
        try client.poll(flow, guiAvailable: true, now: { time })
        guard case .ssh(let request) = flow.pending else {
            Issue.record("Missing SSH fixture")
            return
        }
        if byteCount == 4096 {
            try flow.submit(request, answers: answers, now: time)
            let reply = try #require(replies.first)
            #expect(reply.count == byteCount)
            let actualObject = try object(reply)
            let expectedObject = try object(expected)
            #expect(actualObject.isEqual(expectedObject))
        } else {
            #expect(throws: SSHAuthError.replyDeliveryFailed) {
                try flow.submit(request, answers: answers, now: time)
            }
            #expect(replies.isEmpty)
        }
        #expect(cancels == (byteCount == 4097 ? 1 : 0))
    }

    @Test(arguments: [false, true])
    func sharedSSConfReplyMatchesFixture(approve: Bool) throws {
        let pending = try fixture("ssconf-pending")
        let expected = try fixture(approve ? "ssconf-approve" : "ssconf-decline")
        var replies: [Data] = []
        let client = ProviderPromptWire(scope: try fixtureScope(), read: { pending }, send: {
            replies.append($0)
            return true
        }, cancel: {})
        let flow = client.makePresentation()
        try client.poll(flow, guiAvailable: true, now: { time })
        guard case .redirect(let request) = flow.pending else {
            Issue.record("Missing SSConf fixture")
            return
        }
        if approve { flow.approve(request, now: time) }
        else { flow.windowClosed() }
        let reply = try #require(replies.first)
        let actualObject = try object(reply)
        let expectedObject = try object(expected)
        #expect(actualObject.isEqual(expectedObject))
    }

    @Test(arguments: [16_384, 16_385])
    func pendingWireSizeBoundary(byteCount: Int) throws {
        var bytes = try fixture("ssh-pending")
        bytes.append(Data(repeating: 0x20, count: byteCount - bytes.count))
        var cancels = 0
        let client = ProviderPromptWire(scope: try fixtureScope(), read: { bytes }, send: { _ in
            Issue.record("Polling sent an unexpected reply")
            return false
        }, cancel: { cancels += 1 })
        let flow = client.makePresentation()
        if byteCount == 16_384 {
            try client.poll(flow, guiAvailable: true, now: { time })
            #expect(flow.pending != nil)
            #expect(cancels == 0)
        } else {
            #expect(throws: ProviderPromptWire.Failure.invalidSnapshot) {
                try client.poll(flow, guiAvailable: true, now: { time })
            }
            #expect(flow.pending == nil)
            #expect(cancels == 1)
        }
    }

    @Test(arguments: [false, true])
    func rejectedDeliveryCancelsOnlyWithoutAReplacement(replace: Bool) throws {
        let pending = try fixture("ssh-pending")
        let scope = try fixtureScope()
        let nextID = String(repeating: "b", count: 32)
        let next = try SSHAuthChallenge(id: nextID, kind: "password", prompts: ["Retry"], echo: [false])
        var duringSend: () -> Void = {}
        var cancels = 0
        let client = ProviderPromptWire(scope: scope, read: { pending }, send: { _ in
            duringSend()
            return false
        }, cancel: { cancels += 1 })
        let flow = client.makePresentation()
        try client.poll(flow, guiAvailable: true, now: { time })
        guard case .ssh(let request) = flow.pending else {
            Issue.record("Missing SSH fixture")
            return
        }
        duringSend = {
            if replace {
                do {
                    try flow.observe(.ssh(next), scope: scope, remainingMS: 1000,
                                     pollStarted: time, now: time, guiAvailable: true)
                } catch { Issue.record(error) }
            }
        }
        defer { duringSend = {} }
        #expect(throws: SSHAuthError.replyDeliveryFailed) {
            try flow.submit(request, answers: ["a", "b", "c", "d"], now: time)
        }
        #expect(cancels == (replace ? 0 : 1))
        if replace {
            guard case .ssh(let displayed) = flow.pending else {
                Issue.record("Missing replacement prompt")
                return
            }
            #expect(displayed.challenge.id == nextID)
            #expect(flow.sshErrorCode == nil)
        } else {
            #expect(flow.pending == nil)
            #expect(flow.sshErrorCode == 121)
        }
    }

    private func fixtureScope() throws -> SSHAuthScope {
        let attempt = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        return try SSHAuthScope(attempt: attempt, instance: "fixture", session: "one")
    }

    private func fixture(_ name: String) throws -> Data {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: root.appending(path: "fixtures/provider-prompt-wire/\(name).json"))
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func snapshot(_ scope: SSHAuthScope, ssh: Bool) throws -> Data {
        var fields: [String: Any] = ["Instance": scope.instance, "Session": scope.session,
                                     "Attempt": scope.attempt.uuidString, "ID": id, "RemainingMS": 1000]
        if ssh {
            fields["SSH"] = ["Kind": "password", "Prompts": ["Password"], "Echo": [false]] as [String: Any]
        } else {
            fields["Redirect"] = ["From": "https://a.example.invalid", "To": "https://b.example.invalid"]
        }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
#endif
