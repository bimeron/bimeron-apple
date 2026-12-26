import Foundation
import Testing
@testable import BimeronApp

@MainActor struct LaunchPolicyTests {
    let id = UUID()
    let attempt = CoreAttempt(instance: "core", session: "vpn", attempt: 1)
    var preferences: LaunchPreferences { LaunchPreferences(autoConnect: true, profileID: id) }

    @Test func persistedTargetNeverFallsBack() throws {
        var selection = LaunchPreferences()
        selection.select(id, from: [])
        #expect(selection.profileID == nil)
        selection.select(id, from: [id])
        selection.select(UUID(), from: [id])
        #expect(selection.profileID == id)
        #expect(!selection.autoConnect)
        selection.autoConnect = true
        let saved = try JSONEncoder().encode(selection)
        let restored = try JSONDecoder().decode(LaunchPreferences.self, from: saved)
        #expect(restored.target(in: [UUID()]) == .unavailable(id))
        #expect(restored.target(in: [id]) == .available(id))
        for settings in [LaunchPreferences(profileID: id), restored] {
            let launch = LaunchPolicy(settings)
            launch.evaluate(tunnel: .cleanlyDisconnected, eligible: [UUID()], online: true, awake: true) { _ in
                Issue.record("Replaced unavailable target")
            }
            launch.evaluate(tunnel: .cleanlyDisconnected, eligible: [id], online: true, awake: true) { _ in
                Issue.record("Rearmed launch")
            }
        }
    }

    @Test func launchWaitsAndConsumesBeforeDispatch() {
        let launch = LaunchPolicy(preferences)
        var commands: [UUID] = []
        func refresh(_ tunnel: LaunchPolicy.Tunnel, _ eligible: Set<UUID>?, _ online: Bool, _ awake: Bool) {
            launch.evaluate(tunnel: tunnel, eligible: eligible, online: online, awake: awake) {
                commands.append($0)
                if commands.count == 1 { refresh(.cleanlyDisconnected, [id], true, true) }
            }
        }
        refresh(.unknown, [id], true, true)
        refresh(.cleanlyDisconnected, nil, true, true)
        refresh(.cleanlyDisconnected, [id], false, true)
        refresh(.cleanlyDisconnected, [id], true, false)
        #expect(commands.isEmpty)
        for _ in 0..<10_000 { refresh(.cleanlyDisconnected, [id], true, true) }
        #expect(commands == [id])
    }

    @Test func manualOrExistingSessionWinsBeforeReadiness() {
        for state in [LaunchPolicy.Tunnel.occupied, .cleanupRequired, .unknown] {
            let launch = LaunchPolicy(preferences)
            if state == .unknown { launch.cancel() }
            for tunnel in [state, .cleanlyDisconnected] {
                launch.evaluate(tunnel: tunnel, eligible: tunnel == state ? nil : [id], online: true, awake: true) {
                    _ in Issue.record("Unexpected automatic command")
                }
            }
        }
    }

    @Test func permissionsAndNoticeRouting() async {
        let services = LaunchServices()
        services.bind(attempt)
        await services.setLogin(true) { _ in .requiresApproval }
        #expect(services.login == .requiresApproval)
        await services.setNotifications(true) { false }
        await services.post(.failed, attempt: attempt) { _ in Issue.record("Denied"); return false }
        await services.setNotifications(true) {
            await services.setNotifications(false) { Issue.record("Unexpected prompt"); return true }
            return true
        }
        #expect(!services.notifications)
        await services.setNotifications(true) { true }
        var pages: [Page] = []
        for event in [VPNNotice.recovering, .recovering, .failed, .failed, .connected] {
            await services.post(event, attempt: attempt) { notice in
                LaunchServices.open(notice.rawValue) { pages.append($0) }
                return true
            }
        }
        LaunchServices.open("untrusted") { pages.append($0) }
        #expect(pages == [.profiles, .log, .profiles])
    }

    @Test func recoveryOnlyReflectsReportedFacts() {
        for attempt in 1...10 {
            let facts = VPNRecoveryFacts(state: "reconnecting", reason: "offline", attempt: attempt,
                                         waitSeconds: attempt == 10 ? 60 : nil, canRetryNow: true)
            #expect(facts.attempt == attempt)
            #expect(facts.canRetryNow)
            if attempt == 10 { #expect(facts.waitSeconds == 60) }
        }
        let legacy = VPNRecoveryFacts(state: "reconnecting")
        #expect(legacy.reason == nil && legacy.attempt == nil && legacy.waitSeconds == nil)
        #expect(!legacy.canRetryNow)
    }
}

extension LaunchPolicyTests {
    @Test func loginChangeRejectsConcurrentWrite() async {
        let services = LaunchServices()
        await services.setLogin(true) { _ in
            #expect(services.changingLogin)
            let duplicate = Task { @MainActor in
                await services.setLogin(false) { _ in
                    Issue.record("Concurrent registration")
                    return .disabled
                }
            }
            await duplicate.value
            return .enabled
        }
        #expect(!services.changingLogin && services.login == .enabled)
    }

    @Test func deduplicateOnlySuccessfulDeliveryWithinSession() async {
        let services = LaunchServices()
        services.bind(attempt)
        await services.setNotifications(true) { true }
        var deliveries = 0
        await services.post(.failed, attempt: attempt) { _ in deliveries += 1; return false }
        await services.post(.failed, attempt: attempt) { _ in
            deliveries += 1
            let retry = CoreAttempt(instance: "core", session: "vpn", attempt: 2)
            services.bind(retry)
            await services.post(.failed, attempt: retry) { _ in deliveries += 1; return true }
            return true
        }
        await services.setNotifications(true) { true }
        await services.post(.failed, attempt: attempt) { _ in deliveries += 1; return true }
        let next = CoreAttempt(instance: "core", session: "vpn", attempt: 2)
        services.bind(next)
        await services.post(.failed, attempt: next) { _ in deliveries += 1; return true }
        await services.post(.failed, attempt: attempt) { _ in deliveries += 1; return true }
        services.bind(nil)
        services.bind(next)
        await services.post(.failed, attempt: next) { _ in deliveries += 1; return true }
        #expect(deliveries == 2)
        for independent in [CoreAttempt(instance: "core", session: "new", attempt: 1),
                            CoreAttempt(instance: "restarted", session: "new", attempt: 1)] {
            services.bind(independent)
            await services.post(.failed, attempt: independent) { _ in deliveries += 1; return true }
        }
        #expect(deliveries == 4)
    }

    @Test func queuedStartCannotOutliveStopOrSwitch() {
        for stop in [false, true] {
            let launch = LaunchPolicy(preferences)
            var queued: UUID?
            launch.evaluate(tunnel: .cleanlyDisconnected, eligible: [id], online: true, awake: true) { queued = $0 }
            #expect(queued == id)
            if stop { launch.cancel() }
            launch.commit(id, canConnectWithoutSwitching: { _ in stop }) { _ in Issue.record("Late Start") }
        }
    }

    @Test func emptyLibraryConsumesIntentButLoadingDefers() {
        for loading in [false, true] {
            let launch = LaunchPolicy(preferences)
            var starts: [UUID] = []
            for library: Set<UUID>? in [loading ? nil : [], [id]] {
                launch.evaluate(tunnel: .cleanlyDisconnected, eligible: library, online: true, awake: true) {
                    launch.commit($0, canConnectWithoutSwitching: { _ in true }) { starts.append($0) }
                }
            }
            #expect(starts == (loading ? [id] : []))
        }
    }

    @Test func retryRequiresCurrentBindingAndSupportedRoute() throws {
        let view = RecoveryPresentation()
        let now = Date(timeIntervalSince1970: 0)
        let json = #"{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"},"ReconnectAttempt":10,"ReconnectPhase":"waiting","NextAttemptAt":"1970-01-01T00:01:00Z","LastError":"private"}"#
        func decode(_ status: String) throws -> RecoveryPresentation.Reply {
            let envelope = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"retry_now":true,"event_drops":0,"snapshot":{"status":\#(status)}}}"#
            return try #require(JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(envelope.utf8)).acceptedResult?.recovery)
        }
        let status = try decode(json)
        view.bind(attempt)
        view.update(status, now: now)
        #expect(view.facts?.waitSeconds == 60)
        #expect(view.facts?.reason == nil)
        #expect(view.facts?.canRetryNow == false)
        view.update(status, now: now, supportsRetry: true)
        var commands: [CoreAttempt] = []
        let action = try #require(view.retryAction)
        view.retryNow(action, at: now, available: false) { _ in
            Issue.record("Refresh in progress must not reserve retry")
        }
        #expect(view.retryAction == action)
        for _ in 0..<2 { view.retryNow(action, at: now) { commands.append($0.identity) } }
        view.update(status, now: now, supportsRetry: true)
        #expect(view.facts?.canRetryNow == false)
        view.update(try decode(#"{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"}}"#), now: now, supportsRetry: true)
        #expect(view.facts == VPNRecoveryFacts(state: "reconnecting"))
        view.bind(CoreAttempt(instance: "core", session: "new", attempt: 1))
        view.update(status, now: now, supportsRetry: true)
        #expect(view.facts == nil)
        view.bind(nil)
        view.update(status, now: now, supportsRetry: true)
        view.retryNow(action, at: now) { commands.append($0.identity) }
        #expect(view.facts == nil)
        #expect(commands == [attempt])
        let invalid = VPNRecoveryFacts(state: "unknown", attempt: -1, waitSeconds: -2)
        #expect(invalid.attempt == nil && invalid.waitSeconds == nil)
    }
}

extension LaunchPolicyTests {
    @Test func coordinatorSharesLaunchAndRecoveryLifetimeAcrossWindows() async throws {
        let coordinator = LaunchCoordinator(preferences: preferences)
        var starts: [UUID] = []
        func reopen(ready: Bool) {
            coordinator.observeLaunch(tunnel: .cleanlyDisconnected, eligible: ready ? [id] : nil,
                                      online: true, awake: true, canConnectWithoutSwitching: { _ in true }) {
                starts.append($0)
            }
        }
        reopen(ready: false)
        reopen(ready: true)
        reopen(ready: true)
        #expect(starts == [id])

        await coordinator.services.setNotifications(true) { true }
        coordinator.bind(attempt)
        let json = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"}}}}}"#
        let reply = try #require(JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8)).acceptedResult?.recovery)
        coordinator.recovery.update(reply, now: Date(timeIntervalSince1970: 0))
        #expect(coordinator.recovery.facts?.state == "reconnecting")
        coordinator.beforeStop()
        coordinator.recovery.update(reply, now: Date(timeIntervalSince1970: 0))
        #expect(coordinator.recovery.facts == nil)
        await coordinator.services.post(.failed, attempt: attempt) { _ in
            Issue.record("Stopped session delivered a notification")
            return true
        }
    }
}

extension LaunchPolicyTests {
    @Test func loginAdapterReadsObservedStateAfterDeniedRegistration() async {
        var state = LoginRegistration.disabled
        var writes = 0
        let adapter = LoginItemAdapter(status: { state }, register: {
            writes += 1
            state = .requiresApproval
            throw CocoaError(.userCancelled)
        }, unregister: {
            writes += 1
            state = .disabled
        })
        #expect(await adapter.apply(true) == .requiresApproval)
        #expect(await adapter.apply(true) == .requiresApproval)
        #expect(await adapter.apply(false) == .disabled)
        #expect(writes == 2)
    }

    @Test func notificationAdapterReportsFailuresAndRoutesSafePayloads() async {
        let fixtures: [(VPNNotice, String, Page)] = [
            (.connected, "VPN connected", .profiles),
            (.recovering, "Reconnecting", .profiles),
            (.failed, "VPN connection failed", .log)
        ]
        for (event, title, page) in fixtures {
            var identifiers: Set<String> = []
            let adapter = VPNNotificationAdapter(authorize: { throw CocoaError(.userCancelled) }, submit: { request in
                identifiers.insert(request.identifier)
                #expect(request.content.title == title)
                #expect(request.content.body.isEmpty && request.content.userInfo.isEmpty)
                var destination: Page?
                LaunchServices.open(request.content.categoryIdentifier) { destination = $0 }
                #expect(destination == page)
                if identifiers.count == 1 { throw CocoaError(.userCancelled) }
            })
            #expect(!(await adapter.requestPermission()))
            #expect(!(await adapter.deliver(event) { $0 }))
            #expect(await adapter.deliver(event) { $0 })
            #expect(identifiers.count == 2)
        }
    }
}

extension LaunchPolicyTests {
    @Test func startupReadsStatusWithoutPromptAndCannotOverrideExplicitChoice() async {
        let services = LaunchServices()
        services.readLogin { .requiresApproval }
        #expect(services.login == .requiresApproval)
        await services.readNotifications(false) { true }
        #expect(!services.notifications && !services.notificationsDenied)
        await services.readNotifications(true) { true }
        #expect(services.notifications)
        await services.readNotifications(true) {
            await services.setNotifications(false) { Issue.record("Unexpected prompt"); return true }
            return true
        }
        #expect(!services.notifications)
    }
}

extension LaunchPolicyTests {
    @Test(arguments: [
        (#""version":1"#, #""version":2"#),
        (#""version":1"#, #""version":1,"error":"bad_request""#),
        (#""instance":"core""#, #""instance":"""#),
        (#""attempt":1"#, #""attempt":2"#),
        (#""session":"vpn""#, #""session":"other""#),
        (#","Session":{"id":"vpn","active":true,"mode":"vpn"}"#, "")
    ])
    func rejectedSnapshotCannotProvideRecovery(field: String, replacement: String) throws {
        let baseline = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"}}}}}"#
        let json = baseline.replacingOccurrences(of: field, with: replacement)
        let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        #expect(reply.acceptedResult?.recovery == nil)
    }
}

extension LaunchPolicyTests {
    @Test(arguments: [
        ("connected", "true", "vpn", true),
        ("connected", "false", "vpn", false),
        ("connected", "null", "vpn", false),
        ("connected", "true", "proxy", false),
        ("reconnecting", "true", "vpn", true),
        ("reconnecting", "false", "vpn", false),
        ("reconnecting", "true", "proxy", false),
        ("failed", "false", "vpn", true),
        ("failed", "true", "vpn", true),
        ("failed", "null", "vpn", false),
        ("failed", "false", "proxy", false)
    ])
    func recoveryRequiresStateSpecificVPNSession(state: String, active: String, mode: String, accepted: Bool) throws {
        let json = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"event_drops":0,"snapshot":{"status":{"State":"\#(state)","Attempt":1,"Session":{"id":"vpn","active":\#(active),"mode":"\#(mode)"}}}}}"#
        let envelope = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        #expect((envelope.acceptedResult?.recovery != nil) == accepted)
    }

    @Test func zeroAttemptMustBeExplicitInStatus() throws {
        let baseline = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":0,"event_drops":0,"snapshot":{"status":{"State":"connected","Attempt":0,"Session":{"id":"vpn","active":true,"mode":"vpn"}}}}}"#
        let missing = baseline.replacingOccurrences(of: #""Attempt":0,"#, with: "")
        let decoder = JSONDecoder()
        #expect(try decoder.decode(ProviderStatisticsSnapshot.self, from: Data(baseline.utf8)).acceptedResult?.recovery != nil)
        #expect(try decoder.decode(ProviderStatisticsSnapshot.self, from: Data(missing.utf8)).acceptedResult?.recovery == nil)
    }
}

extension LaunchPolicyTests {
    @Test func retryActionRejectsExpiredAndReplacedBackoff() throws {
        let baseline = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"retry_now":true,"event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"},"ReconnectPhase":"waiting","NextAttemptAt":"1970-01-01T00:01:00Z"}}}}"#
        func decode(_ json: String) throws -> RecoveryPresentation.Reply {
            try #require(JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8)).acceptedResult?.recovery)
        }
        let view = RecoveryPresentation()
        let now = Date(timeIntervalSince1970: 0)
        let first = try decode(baseline)
        view.bind(attempt)
        view.update(first, now: now)
        #expect(view.retryAction == nil)
        let legacy = try decode(baseline.replacingOccurrences(of: #""retry_now":true,"#, with: ""))
        view.update(legacy, now: now, supportsRetry: true)
        #expect(view.retryAction == nil)
        view.update(first, now: now, supportsRetry: true)
        let expired = try #require(view.retryAction)
        #expect(expired.nextAttemptAt == "1970-01-01T00:01:00Z")
        view.retryNow(expired, at: expired.deadline) { _ in Issue.record("Backoff already expired") }

        let next = try decode(baseline.replacingOccurrences(of: "00:01:00Z", with: "00:02:00Z"))
        view.update(next, now: now, supportsRetry: true)
        let replaced = try #require(view.retryAction)
        view.retryNow(expired, at: now) { _ in Issue.record("Backoff was replaced") }
        view.bind(nil)
        view.bind(attempt)
        view.update(next, now: now, supportsRetry: true)
        view.retryNow(replaced, at: now) { _ in Issue.record("Binding was invalidated") }
        var issued: [CoreAttempt] = []
        view.retryNow(try #require(view.retryAction), at: now) { issued.append($0.identity) }
        #expect(issued == [attempt])
    }
}

extension LaunchPolicyTests {
    @Test func retryCancellationConsumesOnlyDispatchedBackoff() throws {
        let json = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"retry_now":true,"event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"},"ReconnectPhase":"waiting","NextAttemptAt":"1970-01-01T00:01:00Z"}}}}"#
        let envelope = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        let reply = try #require(envelope.acceptedResult?.recovery)
        let view = RecoveryPresentation()
        let now = Date(timeIntervalSince1970: 0)
        view.bind(reply.identity)
        view.update(reply, now: now, supportsRetry: true)
        let displayed = try #require(view.retryAction)
        var sends = 0

        view.retryNow(displayed, at: now, available: false) { _ in sends += 1 }
        #expect(view.retryAction == displayed)
        #expect(sends == 0)

        view.retryNow(displayed, at: now) { _ in sends += 1 }
        view.update(reply, now: now, supportsRetry: true)
        view.retryNow(displayed, at: now) { _ in sends += 1 }
        #expect(view.retryAction == nil)
        #expect(sends == 1)
    }
}

extension LaunchPolicyTests {
    @Test func settingsPermissionsExposePendingAndDeniedStates() async {
        let services = LaunchServices()
        await services.setNotifications(true) {
            #expect(services.requestingNotifications)
            await services.readNotifications(true) {
                Issue.record("Refresh during explicit authorization")
                return true
            }
            return false
        }
        #expect(!services.requestingNotifications && services.notificationsDenied)
        await services.readNotifications(false) { true }
        #expect(!services.notifications && !services.notificationsDenied)

        await services.setLogin(true) { _ in
            #expect(services.changingLogin)
            return .disabled
        }
        #expect(!services.changingLogin && services.loginChangeFailure == .enable)
    }
}

extension LaunchPolicyTests {
    @Test func loginFailureClearsOnlyWhenObservedStateReachesRequestedSetting() async {
        let services = LaunchServices()
        await services.setLogin(true) { _ in .disabled }
        services.readLogin { .disabled }
        #expect(services.loginChangeFailure == .enable)
        services.readLogin { .enabled }
        #expect(services.loginChangeFailure == nil)

        await services.setLogin(false) { _ in .requiresApproval }
        #expect(services.loginChangeFailure == .disable)
        services.readLogin { .enabled }
        #expect(services.loginChangeFailure == .disable)
        services.readLogin { .disabled }
        #expect(services.loginChangeFailure == nil)
    }
}

extension LaunchPolicyTests {
    @Test func switchedSessionCancelsSubmittedNoticeAndKeepsNewDelivery() async {
        let services = LaunchServices()
        let next = CoreAttempt(instance: attempt.instance, session: "replacement", attempt: 1)
        services.bind(attempt)
        await services.readNotifications(true) { true }
        var submitted: [String] = []
        var removed: [String] = []
        let adapter = VPNNotificationAdapter(
            authorize: { Issue.record("Delivery must not request permission"); return false },
            submit: { request in
                submitted.append(request.identifier)
                if submitted.count == 1 { services.bind(next) }
            },
            remove: { removed.append($0) }
        )
        await services.post(.recovering, attempt: attempt) { event in await adapter.deliver(event) { $0 } }
        await services.post(.recovering, attempt: attempt) { _ in
            Issue.record("Old session submitted a notice")
            return false
        }
        await services.post(.recovering, attempt: next) { event in await adapter.deliver(event) { $0 } }
        #expect(submitted.count == 2)
        #expect(removed == Array(submitted.prefix(1)))
    }
}
