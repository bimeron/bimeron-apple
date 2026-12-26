#if DEBUG
import BimeronSSHAuth
import SwiftUI

extension View {
    func ssconfConsentFixture(language: String) -> some View {
        modifier(SSConfConsentFixture(language: language))
    }
}

private struct SSConfConsentFixture: ViewModifier {
    let language: String
    @State private var flow = SSConfConsentFixtureFlow()

    func body(content: Content) -> some View {
        content
            .toolbar {
                Button("SSConf fixture") { begin() }
            }
            .sheet(item: Binding(get: { flow.pending }, set: { value in
                if value == nil { flow.windowClosed(now: .now) }
            })) { item in
                SSConfRequestView(request: item.request, language: language) { request, approved in
                    flow.finish(request, approve: approved, now: .now)
                }
            }
    }

    private func begin() {
        do {
            try flow.begin(now: .now) { _, _ in }
        } catch {
            assertionFailure("Invalid SSConf fixture")
        }
    }
}

@MainActor @Observable
final class SSConfConsentFixtureFlow {
    struct Pending: Identifiable {
        let request: SSConfRequest
        var id: UUID { request.scope.attempt }
    }

    private(set) var pending: Pending?
    private var state: SSHAuthState?
    private var reply: ((SSHAuthScope, SSConfRedirect?) -> Void)?

    /// The callback is a fixture sink. This flow has no production transport.
    func begin(now: Date, reply: @escaping (SSHAuthScope, SSConfRedirect?) -> Void) throws {
        guard pending == nil else { return }
        let scope = try SSHAuthScope(attempt: UUID(), instance: "fixture", session: "ssconf")
        let redirect = try SSConfRedirect(id: String(repeating: "a", count: 32),
                                          from: "https://source.example.invalid",
                                          to: "https://target.example.invalid")
        var state = SSHAuthState(scope: scope)
        try state.observeProvider(.redirect(redirect), responseScope: scope, currentScope: scope,
                                  remainingMS: 15_000, pollStarted: now, now: now, guiAvailable: true)
        guard let request = state.redirectRequest else { return }
        self.state = state
        self.reply = reply
        pending = Pending(request: request)
    }

    func finish(_ request: SSConfRequest, approve: Bool, now: Date) {
        guard pending?.request == request, var state else { return }
        let decision = try? state.decide(request, approve: approve, currentScope: state.scope, now: now)
        let send = reply
        reply = nil
        self.state = nil
        pending = nil
        send?(state.scope, decision)
    }

    func windowClosed(now: Date) {
        guard let request = pending?.request else { return }
        finish(request, approve: false, now: now)
    }
}
#endif
