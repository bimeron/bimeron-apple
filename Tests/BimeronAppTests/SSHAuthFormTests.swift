import BimeronSSHAuth
import Foundation
import Testing
@testable import BimeronApp

@MainActor
struct SSHAuthFormTests {
    private let now = Date(timeIntervalSince1970: 1000)

    private func pending() throws -> (SSHAuthState, SSHAuthRequest) {
        let scope = try SSHAuthScope(attempt: UUID(), instance: "fixture", session: "one")
        var state = SSHAuthState(scope: scope)
        let question = try SSHAuthChallenge(id: String(repeating: "a", count: 32), kind: "password",
                                            prompts: ["Password"], echo: [false])
        try state.observeProvider(.ssh(question), responseScope: scope, currentScope: scope,
                                  remainingMS: 1000, pollStarted: now, now: now, guiAvailable: true)
        let request = try state.requestForPresentation(guiAvailable: true, now: now)
        return (state, try #require(request))
    }

    @Test func failedDeliveryAfterConsumptionClosesOnceWithEmptyFields() throws {
        var (state, request) = try pending()
        let form = SSHAuthForm()
        form.answers[0] = "fixture"
        var outcomes: [SSHAuthForm.Outcome] = []
        func close(_ outcome: SSHAuthForm.Outcome) {
            #expect(form.finished)
            #expect(form.answers.allSatisfy { $0.isEmpty })
            outcomes.append(outcome)
            form.cancel { outcomes.append($0) } // Sheet disappearance.
        }
        form.send(request, now: now, submit: { displayed, answers in
            try state.consume(displayed, answers: answers, currentScope: state.scope, now: now)
            throw SSHAuthError.replyDeliveryFailed
        }, complete: close)
        #expect(state.challenge == nil)
        #expect(outcomes == [.deliveryFailed])
    }

    @Test func invalidInputStaysOpenUntilExplicitCancel() throws {
        let (_, request) = try pending()
        let form = SSHAuthForm()
        form.answers[0] = "fixture"
        var outcomes: [SSHAuthForm.Outcome] = []
        form.send(request, now: now, submit: { _, _ in throw SSHAuthError.invalidAnswers }) {
            outcomes.append($0)
        }
        #expect(form.tooLarge && !form.finished)
        #expect(outcomes.isEmpty)
        form.cancel { outcomes.append($0) }
        #expect(outcomes == [.cancelled])
        #expect(form.answers.allSatisfy { $0.isEmpty })
    }
}
