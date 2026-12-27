import AppKit
import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@Test func quitConfirmationRequiresReachableActiveSession() {
    #expect(!QuitDecision.needsConfirmation(reachable: true, active: false))
    #expect(!QuitDecision.needsConfirmation(reachable: false, active: true))
    #expect(QuitDecision.needsConfirmation(reachable: true, active: true))
}

@MainActor @Test func quitChoices() async {
    #expect(await QuitDecision.resolve(.keepRunning) { Issue.record("Unexpected Stop"); return nil } == .terminate)
    #expect(await QuitDecision.resolve(.cancel) { Issue.record("Unexpected Stop"); return nil } == .stayOpen)
    #expect(await QuitDecision.resolve(.disconnect) { nil } == .terminate)
    #expect(await QuitDecision.resolve(.disconnect) { "Stop failed" } == .error("Stop failed"))
    #expect(await QuitDecision.resolve(.disconnect) { "Timeout" } == .error("Timeout"))
}

@MainActor @Test func failedDisconnectLeavesQuitChoicesAvailable() async {
    var attempts = 0
    func stop() async -> String? {
        attempts += 1
        return attempts == 1 ? "Stop failed" : nil
    }
    #expect(await QuitDecision.resolve(.disconnect, stop: stop) == .error("Stop failed"))
    #expect(await QuitDecision.resolve(.cancel, stop: stop) == .stayOpen)
    #expect(attempts == 1)
    #expect(await QuitDecision.resolve(.disconnect, stop: stop) == .terminate)
    #expect(attempts == 2)
}

@MainActor @Test func quitPreparationReturnsWhenStatusRefreshHangs() async throws {
    let command = TunnelCommand()
    var callback: CheckedContinuation<Void, Never>?
    let ready = await QuitDecision.prepare(using: command, deadline: .now + .milliseconds(500)) {
        await withCheckedContinuation { callback = $0 }
    }
    #expect(!ready)
    #expect(!command.pending)
    defer { callback?.resume() }
    let retry = await QuitDecision.prepare(using: command, deadline: .now + .seconds(1)) {
        #expect(callback != nil)
    }
    #expect(retry)
}

@Test func quitStopDetailsNeverExposeUnderlyingErrorText() {
    let raw = "session_stop_failed key=fixture-secret profile=/private/example"
    let failure = QuitStopFailure(stopError: raw)
    #expect(failure == .cleanupUnconfirmed)
    #expect(failure.details.contains("Cleanup status: unverified."))
    #expect(failure.details.contains("Check VPN status in Bimeron, then retry Quit when ready."))
    #expect(!failure.details.joined().contains("fixture-secret"))
    #expect(!failure.details.joined().contains("/private/example"))
    let timeout = QuitStopFailure(stopError: "VPN could not be stopped in time. The app will stay open.")
    #expect(timeout == .stopTimedOut)
    #expect(timeout.details.first != QuitStopFailure.preparationTimedOut.details.first)
}

@Test func quitRetryRequiresSameIdentifiedTargetWithinOriginalDeadline() {
    let identity = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let target = TunnelStopTarget(configurationID: identity.profileID.uuidString, identity: identity)
    let replacement = TunnelStopTarget(configurationID: target.configurationID, identity: .init(
        profileID: identity.profileID, attemptID: UUID(), instanceID: identity.instanceID))
    let unidentified = TunnelStopTarget(configurationID: target.configurationID, identity: nil)
    let now = ContinuousClock.now
    let deadline = now + .seconds(15)
    #expect(QuitDecision.canRetryStop(expected: target, current: target, ready: true, now: now, deadline: deadline))
    #expect(!QuitDecision.canRetryStop(expected: target, current: replacement, ready: true, now: now, deadline: deadline))
    #expect(!QuitDecision.canRetryStop(expected: unidentified, current: unidentified, ready: true, now: now, deadline: deadline))
    #expect(!QuitDecision.canRetryStop(expected: target, current: nil, ready: true, now: now, deadline: deadline))
    #expect(!QuitDecision.canRetryStop(expected: target, current: target, ready: false, now: now, deadline: deadline))
    #expect(!QuitDecision.canRetryStop(expected: target, current: target, ready: true, now: deadline, deadline: deadline))
}

@Test func quitStopDetailsDistinguishKnownReasons() {
    let failure = "Core could not finish stopping the connection. Check the failure reason and connection status."
    #expect(QuitStopFailure(stopError: failure) == .stopFailed)
    #expect(QuitStopFailure(stopError: failure, recoveryReason: "VPN cleanup could not be confirmed.") == .cleanupUnconfirmed)
    #expect(QuitStopFailure(stopError: failure, recoveryReason:
        "The VPN operation has an unknown outcome. Reopen Bimeron if it does not finish.") == .stopPending)
    #expect(QuitStopFailure(stopError:
        "The connection changed before the request completed. Check its current status and try again.") == .targetChanged)
}

@MainActor @Test func quitRetryAcceptsObservedStopFailureButRejectsUnknownCleanup() async throws {
    let identity = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let original = TunnelStopTarget(configurationID: identity.profileID.uuidString, identity: identity)
    let replaced = TunnelStopTarget(configurationID: original.configurationID, identity: .init(
        profileID: identity.profileID, attemptID: UUID(), instanceID: identity.instanceID))
    let connection = CoreConnection(recoveryFixture: (original, .seconds(1), { _ in
        Issue.record("The fixture must not call recovery")
    }))
    let now = ContinuousClock.now
    let deadline = now + .seconds(15)
    func mayRetry(current: TunnelStopTarget?) -> Bool {
        QuitDecision.canRetryStop(expected: original, current: current,
                                  ready: connection.reachable && connection.canStop,
                                  recoveryReason: connection.recoveryReasonKey, now: now, deadline: deadline)
    }

    connection.observePacketCleanup(nil, state: .connected, active: true, reachable: true)
    connection.observePacketStopFailure()
    #expect(connection.recoveryReasonKey == QuitStopFailure.stopFailedKey)
    #expect(mayRetry(current: connection.stopTarget))
    #expect(!mayRetry(current: replaced))
    connection.observePacketCleanup(.unknown, state: .connected, active: true, reachable: true)
    #expect(connection.canStop)
    #expect(!mayRetry(current: connection.stopTarget))
    connection.observePacketCleanup(.unknown, state: .stopped, active: false, reachable: true)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let profile = try await library.add(ConfigDocument.new(name: "Fixture", key: "socks5://192.0.2.1:1080"))
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults, connection: connection)
    await model.load()
    #expect(model.profiles.first?.id == profile.id)
    #expect(!connection.canStart)
    #expect(model.action(for: profile.id) == nil)
    connection.observePacketCleanup(.confirmed, state: .stopped, active: false, reachable: true)
    #expect(connection.canStart)
    #expect(model.action(for: profile.id) == .connect(profile, nil))
}

@Test(arguments: [false, true])
@MainActor func quitErrorAlertDisclosesSafeDetailsAndRechecksRetry(changedTarget: Bool) async {
    let identity = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let original = TunnelStopTarget(configurationID: identity.profileID.uuidString, identity: identity)
    let replacement = TunnelStopTarget(configurationID: original.configurationID, identity: .init(
        profileID: identity.profileID, attemptID: UUID(), instanceID: identity.instanceID))
    var target = original
    let now = ContinuousClock.now
    let deadline = now + .seconds(15)
    let raw = "stop failed token=fixture-secret file=/private/fixture"
    var stoppedTargets: [TunnelStopTarget] = []
    var presented = 0

    let outcome = await AppDelegate.resolveQuit(.disconnect, stop: {
        stoppedTargets.append(target)
        return stoppedTargets.count == 1 ? raw : nil
    }, recoveryReason: { QuitStopFailure.stopFailedKey }, retryBlock: {
        QuitDecision.canRetryStop(expected: original, current: target, ready: true,
                                  recoveryReason: QuitStopFailure.stopFailedKey,
                                  now: now, deadline: deadline) ? nil : .targetChanged
    }, translate: { $0 }, present: { alert in
        presented += 1
        #expect(alert.alertStyle == .warning)
        #expect(alert.messageText == "VPN stop could not be verified. The app will stay open.")
        #expect(!alert.informativeText.contains("fixture-secret"))
        #expect(!alert.informativeText.contains("/private/fixture"))
        switch presented {
        case 1:
            #expect(alert.informativeText.isEmpty)
            #expect(alert.buttons.map(\.title) == ["OK", "Show Details…", "Retry"])
            #expect(alert.buttons.last?.keyEquivalent == "")
            return .alertSecondButtonReturn
        case 2:
            #expect(alert.informativeText.contains("Cleanup status: unverified."))
            #expect(alert.buttons.map(\.title) == ["OK", "Hide Details…", "Retry"])
            if changedTarget { target = replacement }
            return .alertThirdButtonReturn
        default:
            #expect(alert.buttons.map(\.title) == ["OK", "Show Details…"])
            return .alertFirstButtonReturn
        }
    })

    #expect(presented == (changedTarget ? 3 : 2))
    #expect(stoppedTargets == (changedTarget ? [original] : [original, original]))
    #expect(outcome == (changedTarget ? .error(raw) : .terminate))
}
