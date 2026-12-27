#if DEBUG
import BimeronSSHAuth
import Foundation
import Testing
@testable import BimeronApp

@MainActor
struct ProviderPromptPresentationTests {
    private let now = Date(timeIntervalSince1970: 1000)
    private let id = String(repeating: "a", count: 32)

    private func scope() throws -> SSHAuthScope {
        try SSHAuthScope(attempt: UUID(), instance: "fixture", session: "one")
    }

    private func poll(_ flow: ProviderPromptPresentation, _ prompt: ProviderPrompt,
                      _ scope: SSHAuthScope, guiAvailable: Bool = true) throws {
        try flow.observe(prompt, scope: scope, remainingMS: 1000, pollStarted: now, now: now,
                         guiAvailable: guiAvailable)
    }

    @Test func lateCloseAndReplyCannotAffectReplacementAttempt() throws {
        var declined: [SSHAuthScope] = []
        let flow = ProviderPromptPresentation(transport: .init(ssh: { _, _, _ in
            Issue.record("Stale reply reached the fixture")
            return false
        }, approve: { _, _ in false }, decline: { scope, _ in declined.append(scope) }))
        let old = try scope()
        let current = try scope()
        let challenge = try SSHAuthChallenge(id: id, kind: "password", prompts: ["Password"], echo: [false])
        flow.setScope(old)
        try poll(flow, .ssh(challenge), old)
        guard case .ssh(let request) = flow.pending else {
            Issue.record("Missing SSH sheet")
            return
        }
        flow.setScope(current)
        #expect(flow.pending == nil)
        try poll(flow, .ssh(challenge), current)
        flow.decline(.ssh(request))
        #expect(throws: SSHAuthError.staleChallenge) {
            try flow.submit(request, answers: ["fixture"], now: now)
        }
        #expect(declined.isEmpty)
        flow.windowClosed()
        #expect(declined == [current])
    }

    @Test func failedSSHDeliveryClearsSheetAndExposesOnlyCode121() throws {
        var sends = 0
        let flow = ProviderPromptPresentation(transport: .init(ssh: { _, _, _ in
            sends += 1
            return false
        }, approve: { _, _ in false }, decline: { _, _ in Issue.record("Delivery failure is not cancellation") }))
        let scope = try scope()
        flow.setScope(scope)
        try poll(flow, .ssh(SSHAuthChallenge(id: id, kind: "password", prompts: ["Password"], echo: [false])), scope)
        guard case .ssh(let request) = flow.pending else {
            Issue.record("Missing SSH sheet")
            return
        }
        #expect(throws: SSHAuthError.replyDeliveryFailed) {
            try flow.submit(request, answers: ["fixture"], now: now)
        }
        #expect(flow.pending == nil)
        #expect(flow.sshErrorCode == 121)
        flow.windowClosed()
        #expect(sends == 1)
    }

    @Test func redirectRequiresGUIAndApprovesOnlyTheDisplayedHop() throws {
        var approved: [SSConfRedirect] = []
        let flow = ProviderPromptPresentation(transport: .init(ssh: { _, _, _ in false },
            approve: { _, hop in approved.append(hop); return true }, decline: { _, _ in }))
        let redirect = try SSConfRedirect(id: id, from: "https://a.example.invalid", to: "https://b.example.invalid")
        let first = try scope()
        flow.setScope(first)
        #expect(throws: SSHAuthError.presentationUnavailable) {
            try poll(flow, .redirect(redirect), first, guiAvailable: false)
        }
        #expect(flow.pending == nil)
        let retry = try scope()
        flow.setScope(retry)
        try poll(flow, .redirect(redirect), retry)
        #expect(approved.isEmpty)
        guard case .redirect(let request) = flow.pending else {
            Issue.record("Missing consent sheet")
            return
        }
        flow.approve(request, now: now)
        flow.approve(request, now: now)
        #expect(approved == [redirect])
        #expect(flow.pending == nil)
        #expect(flow.sshErrorCode == nil)
    }
    @Test func reentrantSSHReplyCannotResendOrClearReplacement() throws {
        let first = try scope()
        let next = try scope()
        let challenge = try SSHAuthChallenge(id: id, kind: "password", prompts: ["Password"], echo: [false])
        var onSend: () -> Void = {}
        let flow = ProviderPromptPresentation(transport: .init(ssh: { _, _, _ in
            onSend()
            return false
        }, approve: { _, _ in false }, decline: { _, _ in }))
        flow.setScope(first)
        try poll(flow, .ssh(challenge), first)
        guard case .ssh(let request) = flow.pending else {
            Issue.record("Missing SSH sheet")
            return
        }
        var sends = 0
        onSend = {
            sends += 1
            guard sends == 1 else { return }
            #expect(throws: SSHAuthError.staleChallenge) {
                try flow.submit(request, answers: ["duplicate"], now: now)
            }
            flow.setScope(next)
            do { try poll(flow, .ssh(challenge), next) }
            catch { Issue.record(error) }
        }
        defer { onSend = {} }
        #expect(throws: SSHAuthError.replyDeliveryFailed) {
            try flow.submit(request, answers: ["fixture"], now: now)
        }
        #expect(sends == 1)
        #expect(flow.pending?.id != nil)
        #expect(flow.pending?.id != ProviderPromptPresentation.Item.ssh(request).id)
        #expect(flow.sshErrorCode == nil)
    }

    @Test func failedApprovalCannotCancelReplacementDuringCallback() throws {
        let first = try scope()
        let next = try scope()
        let redirect = try SSConfRedirect(id: id, from: "https://a.example.invalid", to: "https://b.example.invalid")
        var onApprove: () -> Void = {}
        let flow = ProviderPromptPresentation(transport: .init(ssh: { _, _, _ in false },
            approve: { _, _ in onApprove(); return false }, decline: { _, _ in }))
        flow.setScope(first)
        try poll(flow, .redirect(redirect), first)
        guard case .redirect(let request) = flow.pending else {
            Issue.record("Missing consent sheet")
            return
        }
        onApprove = {
            flow.setScope(next)
            do { try poll(flow, .redirect(redirect), next) }
            catch { Issue.record(error) }
        }
        defer { onApprove = {} }
        flow.approve(request, now: now)
        #expect(!flow.consentDeliveryFailed)
        #expect(flow.pending?.id == .redirect(next, id))
    }
    @Test(arguments: [false, true])
    func failedReplyPreservesNewPromptInSameScope(redirect: Bool) throws {
        let scope = try scope()
        let nextID = String(repeating: "b", count: 32)
        let next = try SSHAuthChallenge(id: nextID, kind: "password", prompts: ["Retry"], echo: [false])
        var onReply: () -> Bool = { false }
        let flow = ProviderPromptPresentation(transport: .init(
            ssh: { _, _, _ in onReply() }, approve: { _, _ in onReply() }, decline: { _, _ in }))
        flow.setScope(scope)
        onReply = {
            do { try poll(flow, .ssh(next), scope) }
            catch { Issue.record(error) }
            return false
        }
        defer { onReply = { false } }
        if redirect {
            let hop = try SSConfRedirect(id: id, from: "https://a.example.invalid", to: "https://b.example.invalid")
            try poll(flow, .redirect(hop), scope)
            let item = try #require(flow.pending)
            guard case .redirect(let request) = item else { Issue.record("Missing consent sheet"); return }
            flow.approve(request, now: now)
        } else {
            let question = try SSHAuthChallenge(id: id, kind: "password", prompts: ["Password"], echo: [false])
            try poll(flow, .ssh(question), scope)
            let item = try #require(flow.pending)
            guard case .ssh(let request) = item else { Issue.record("Missing SSH sheet"); return }
            #expect(throws: SSHAuthError.replyDeliveryFailed) {
                try flow.submit(request, answers: ["fixture"], now: now)
            }
        }
        let item = try #require(flow.pending)
        guard case .ssh(let request) = item else { Issue.record("Missing replacement sheet"); return }
        #expect(request.challenge.id == nextID)
        #expect(flow.sshErrorCode == nil)
        #expect(!flow.consentDeliveryFailed)
        try poll(flow, .ssh(next), scope)
        #expect(flow.pending?.id == item.id)
    }
}
#endif
