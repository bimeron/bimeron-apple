import BimeronSSHAuth
import SwiftUI

extension View {
    func providerPromptPresentationSheets(_ flow: ProviderPromptPresentation, language: String) -> some View {
        sheet(item: Binding(get: { flow.pending }, set: { _ in })) { item in
            switch item {
            case .ssh(let request):
                SSHAuthRequestView(request: request, language: language, submit: { request, answers in
                    try flow.submit(request, answers: answers, now: .now)
                }, finish: { request, outcome in
                    if outcome == .cancelled { flow.decline(.ssh(request)) }
                })
            case .redirect(let request):
                SSConfRequestView(request: request, language: language) { request, approved in
                    if approved { flow.approve(request, now: .now) }
                    else { flow.decline(.redirect(request)) }
                }
            }
        }
        .onDisappear { flow.windowClosed() }
    }
}

@MainActor @Observable
final class ProviderPromptPresentation {
    enum Item: Identifiable {
        enum ID: Hashable {
            case ssh(SSHAuthRequest.ID)
            case redirect(SSHAuthScope, String)

            var wireChallengeID: String {
                switch self {
                case .ssh(let id): id.challengeID
                case .redirect(_, let id): id
                }
            }
        }
        case ssh(SSHAuthRequest)
        case redirect(SSConfRequest)

        var id: ID {
            switch self {
            case .ssh(let request): .ssh(request.id)
            case .redirect(let request): .redirect(request.scope, request.redirect.id)
            }
        }
    }

    struct Transport {
        let ssh: (SSHAuthScope, String, [String]) -> Bool
        let approve: (SSHAuthScope, SSConfRedirect) -> Bool
        let decline: (SSHAuthScope, Item.ID) -> Void
        var cancelAfterFailedDelivery: (SSHAuthScope, Item.ID) -> Void = { _, _ in }
    }

    static let sshDeliveryErrorCode = 121
    private(set) var pending: Item?
    private(set) var sshErrorCode: Int?
    private(set) var consentDeliveryFailed = false
    private var state: SSHAuthState?
    private(set) var presentationRevision = UUID()
    private let transport: Transport

    init(transport: Transport) { self.transport = transport }

    func setScope(_ scope: SSHAuthScope?) {
        guard scope != state?.scope else { return }
        presentationRevision = UUID()
        pending = nil
        sshErrorCode = nil
        consentDeliveryFailed = false
        state = scope.map(SSHAuthState.init(scope:))
    }

    func observe(_ prompt: ProviderPrompt?, scope: SSHAuthScope, remainingMS: Int64,
                 pollStarted: Date, now: Date, guiAvailable: Bool) throws {
        guard var state, state.scope == scope else { throw SSHAuthError.staleChallenge }
        defer { self.state = state }
        do {
            try state.observeProvider(prompt, responseScope: scope, currentScope: state.scope,
                                      remainingMS: remainingMS, pollStarted: pollStarted, now: now,
                                      guiAvailable: guiAvailable)
            let item: Item?
            if let request = try state.requestForPresentation(guiAvailable: guiAvailable, now: now) {
                item = .ssh(request)
            } else {
                item = state.redirectRequest.map(Item.redirect)
            }
            if let item, item.id != pending?.id { presentationRevision = UUID() }
            pending = item
        } catch {
            pending = nil
            throw error
        }
    }

    func submit(_ request: SSHAuthRequest, answers: [String], now: Date) throws {
        guard var state, pending?.id == Item.ssh(request).id else { throw SSHAuthError.staleChallenge }
        do {
            try state.consumeMailboxReply(request, answers: answers, currentScope: state.scope, now: now)
        } catch SSHAuthError.invalidAnswers {
            throw SSHAuthError.invalidAnswers
        } catch SSHAuthError.requestTooLarge {
            throw SSHAuthError.requestTooLarge
        } catch {
            self.state = state
            pending = nil
            throw error
        }
        self.state = state
        pending = nil
        let revision = presentationRevision
        guard transport.ssh(request.scope, request.challenge.id, answers) else {
            if presentationRevision == revision, self.state?.scope == request.scope {
                self.state?.cancel()
                pending = nil
                sshErrorCode = Self.sshDeliveryErrorCode
                transport.cancelAfterFailedDelivery(request.scope, Item.ssh(request).id)
            }
            throw SSHAuthError.replyDeliveryFailed
        }
    }

    func approve(_ request: SSConfRequest, now: Date) {
        guard var state, pending?.id == Item.redirect(request).id else { return }
        guard let hop = try? state.decide(request, approve: true, currentScope: state.scope, now: now) else {
            decline(.redirect(request))
            return
        }
        self.state = state
        pending = nil
        let revision = presentationRevision
        if !transport.approve(request.scope, hop), presentationRevision == revision, self.state?.scope == request.scope {
            self.state?.cancel()
            pending = nil
            consentDeliveryFailed = true
            transport.cancelAfterFailedDelivery(request.scope, Item.redirect(request).id)
        }
    }

    func decline(_ item: Item) {
        guard let scope = state?.scope, pending?.id == item.id else { return }
        state?.cancel()
        pending = nil
        transport.decline(scope, item.id)
    }

    func invalidateScope(_ scope: SSHAuthScope) -> Bool {
        guard state?.scope == scope else { return false }
        state?.cancel()
        pending = nil
        return true
    }

    func reportWireDeliveryFailure(scope: SSHAuthScope, revision: UUID, ssh: Bool) -> Bool {
        guard presentationRevision == revision, invalidateScope(scope) else { return false }
        if ssh { sshErrorCode = Self.sshDeliveryErrorCode }
        else { consentDeliveryFailed = true }
        return true
    }

    func windowClosed() {
        if let pending { decline(pending) }
    }
}
