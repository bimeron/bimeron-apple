import Foundation
import XCTest
@testable import BimeronSSHAuth

final class ProviderPromptTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1000)
    private let id = String(repeating: "a", count: 32)

    private func makeState() throws -> SSHAuthState {
        SSHAuthState(scope: try SSHAuthScope(attempt: UUID(), instance: "provider", session: "session"))
    }

    private func poll(_ state: inout SSHAuthState, _ prompt: ProviderPrompt?, ms: Int64 = 30_000,
                      elapsed: Double = 0, gui: Bool = true, response: SSHAuthScope? = nil) throws {
        try state.observeProvider(prompt, responseScope: response ?? state.scope, currentScope: state.scope,
                                  remainingMS: ms, pollStarted: start, now: start.addingTimeInterval(elapsed),
                                  guiAvailable: gui)
    }

    private func question() throws -> ProviderPrompt {
        .ssh(try SSHAuthChallenge(id: id, kind: "password", prompts: ["private"], echo: [false]))
    }

    private func hop() throws -> SSConfRedirect {
        try SSConfRedirect(id: id, from: "https://a.example", to: "https://b.example:8443")
    }

    func testCoreTimeIncludesPollLatencyAndOnlyShrinks() throws {
        var state = try makeState()
        try poll(&state, question(), ms: 200_000)
        XCTAssertEqual(state.deadline, start.addingTimeInterval(120))
        let displayed = try XCTUnwrap(state.requestForPresentation(guiAvailable: true, now: start))
        try poll(&state, question(), ms: 850, elapsed: 0.3)
        try poll(&state, question(), elapsed: 0.4)
        XCTAssertEqual(state.deadline, start.addingTimeInterval(0.85))
        XCTAssertThrowsError(try state.consume(displayed, answers: ["fixture"], currentScope: state.scope,
                                                now: start.addingTimeInterval(0.85)))
        XCTAssertNil(state.challenge)
        XCTAssertThrowsError(try poll(&state, question(), elapsed: 1))
    }

    func testUnavailableExpiredAndForeignResponsesFailClosed() throws {
        for prompt in try [question(), .redirect(hop())] {
            for mode in 0...3 {
                var state = try makeState()
                let foreign = try makeState().scope
                XCTAssertThrowsError(try poll(&state, prompt, ms: mode == 0 ? 0 : 1000,
                                              elapsed: mode == 1 ? 1 : 0, gui: mode != 2,
                                              response: mode == 3 ? foreign : nil))
                XCTAssertNil(state.challenge)
                XCTAssertNil(state.redirectRequest)
                XCTAssertThrowsError(try poll(&state, prompt))
            }
        }
    }

    func testConsentBoundToOneHopAndRetry() throws {
        let redirect = try hop()
        var first = try makeState()
        try poll(&first, .redirect(redirect))
        let declined = try XCTUnwrap(first.redirectRequest)
        XCTAssertNil(try first.decide(declined, approve: false, currentScope: first.scope, now: start))
        XCTAssertThrowsError(try poll(&first, .redirect(redirect)))
        var retry = try makeState()
        try poll(&retry, .redirect(redirect))
        XCTAssertThrowsError(try retry.decide(declined, approve: true, currentScope: retry.scope, now: start))
        let current = try XCTUnwrap(retry.redirectRequest)
        XCTAssertEqual(try retry.decide(current, approve: true, currentScope: retry.scope, now: start), redirect)
        XCTAssertThrowsError(try retry.decide(current, approve: true, currentScope: retry.scope, now: start))
        XCTAssertFalse(String(reflecting: current).contains("example"))
        var cancelled = try makeState()
        try poll(&cancelled, .redirect(redirect))
        let late = try XCTUnwrap(cancelled.redirectRequest)
        cancelled.cancel()
        XCTAssertThrowsError(try cancelled.decide(late, approve: true, currentScope: cancelled.scope, now: start))
    }

    func testClearedRedirectCannotBeApprovedOrRevived() throws {
        var state = try makeState()
        let redirect = try hop()
        try poll(&state, .redirect(redirect))
        let displayed = try XCTUnwrap(state.redirectRequest)

        try poll(&state, nil)
        XCTAssertNil(state.redirectRequest)
        XCTAssertThrowsError(try state.decide(displayed, approve: true, currentScope: state.scope, now: start))
        XCTAssertThrowsError(try poll(&state, .redirect(redirect)))
    }

    func testRejectsChangedHopAndSecretBearingURLs() throws {
        var state = try makeState()
        let redirect = try hop()
        try poll(&state, .redirect(redirect))
        let reversed = try SSConfRedirect(id: id, from: redirect.to, to: redirect.from)
        XCTAssertThrowsError(try poll(&state, .redirect(reversed)))
        XCTAssertNil(state.redirectRequest)
        for value in ["http://b", "https://user@b", "https://b/path", "https://b?key", "https://b#key",
                      "https://b%0a", "https://b:65536", "https://b\n", redirect.from] {
            XCTAssertThrowsError(try SSConfRedirect(id: id, from: redirect.from, to: value))
        }
    }
}

extension ProviderPromptTests {
    func testProviderEnvelopeCountsEscapedScopeBeforeDelivery() throws {
        let scope = try SSHAuthScope(attempt: UUID(), instance: String(repeating: "&", count: 2800), session: "s")
        var state = SSHAuthState(scope: scope)
        try poll(&state, question())
        let request = try XCTUnwrap(state.requestForPresentation(guiAvailable: true, now: start))
        XCTAssertThrowsError(try state.submitToMailbox(request, answers: [""], currentScope: scope, now: start) { _, _, _ in
            XCTFail("Oversized envelope reached the mailbox")
            return true
        }) { XCTAssertEqual($0 as? SSHAuthError, .requestTooLarge) }
    }

    func testDeliveryFailureIsTerminalAndDoesNotExposeAnswers() throws {
        var state = try makeState()
        try poll(&state, question())
        let request = try XCTUnwrap(state.requestForPresentation(guiAvailable: true, now: start))
        let secret = "private-fixture-answer"
        var attempts = 0
        func reply() throws {
            try state.submitToMailbox(request, answers: [secret], currentScope: state.scope, now: start) {
                scope, challengeID, answers in
                attempts += 1
                XCTAssertEqual(scope, request.scope)
                XCTAssertEqual(challengeID, self.id)
                XCTAssertTrue(answers == [secret])
                return false
            }
        }
        XCTAssertThrowsError(try reply()) {
            XCTAssertEqual($0 as? SSHAuthError, .replyDeliveryFailed)
            XCTAssertFalse(String(reflecting: $0).contains(secret))
        }
        XCTAssertThrowsError(try reply())
        XCTAssertEqual(attempts, 1)
        XCTAssertThrowsError(try poll(&state, question()))
        XCTAssertFalse(String(reflecting: state).contains(secret))
    }

    func testDeliveredReplyAllowsAnotherChallengeAndRejectsLateSubmission() throws {
        var state = try makeState()
        try poll(&state, question())
        let first = try XCTUnwrap(state.requestForPresentation(guiAvailable: true, now: start))
        try state.submitToMailbox(first, answers: ["fixture"], currentScope: state.scope, now: start) { _, _, _ in true }
        let next = try SSHAuthChallenge(id: String(repeating: "b", count: 32), kind: "keyboard_interactive",
                                        prompts: ["OTP"], echo: [false])
        try poll(&state, .ssh(next))
        XCTAssertThrowsError(try state.submitToMailbox(first, answers: ["late"], currentScope: state.scope,
                                                       now: start) { _, _, _ in
            XCTFail("Late reply reached the mailbox")
            return true
        })
        XCTAssertEqual(state.challenge, next)
        XCTAssertThrowsError(try state.requireRuntimeSending())
    }
}
