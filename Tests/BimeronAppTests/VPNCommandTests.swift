import BimeronDaemon
import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@MainActor final class TunnelFixture: VPNCommands {
    var retryTarget: PacketTunnelRetryTarget?
    var beforeRetryDispatch: () async throws -> Void = {}
    var afterRetryDispatch: () async throws -> Void = {}

    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws {
        #expect(expected == retryTarget)
        try await beforeRetryDispatch()
        try Task.checkCancellation()
        try onDispatch()
        calls.append("retry")
        try await afterRetryDispatch()
        try Task.checkCancellation()
    }

    var state: LifecycleState = .unknown
    var active = true
    let legacyID = UUID().uuidString
    var stopTarget: TunnelStopTarget? {
        active ? TunnelStopTarget(configurationID: identity?.profileID.uuidString ?? legacyID, identity: identity) : nil
    }
    var onManualStop: () -> Void = {}
    var disconnected = true
    var activeProfileID: UUID?
    var profileOwnership: VPNProfileOwnership?
    var identity: TunnelIdentity? = .init(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    var recoveryReasonKey: String?
    var canStart: Bool { !active && recoveryReasonKey == nil }
    var stopAllowed = true
    var canStop: Bool { active && stopAllowed }
    var reachable = true
    let usesPacketTunnel = true
    var clock = ContinuousClock.now
    var calls: [String] = []
    var onStop: () throws -> Void = {}
    var recoverable = false

    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws {
        #expect(expected == identity)
        #expect(deadline == clock + .seconds(15))
        calls.append("stop")
        try onStop()
        guard let id = identity else { throw TunnelBarrierError.unconfirmed }
        let current = Data("""
        {"profile_id":"\(id.profileID)","attempt_id":"\(id.attemptID)","instance_id":"\(id.instanceID)","state":"confirmed"}
        """.utf8)
        let reader = TunnelAckReader { $0 == .current ? current : Data("1".utf8) }
        try await waitForTunnelCleanup(deadline: .init(end: deadline), now: { self.clock }, observe: {
            reader.cleanup(for: expected, disconnected: self.disconnected)
        }, pause: { self.clock = deadline })
        active = false
        activeProfileID = nil
    }

    func recoverVPN() async throws {
        calls.append("recover")
        guard recoverable else { throw CocoaError(.fileReadUnknown) }
        recoveryReasonKey = nil
        active = false
        activeProfileID = nil
    }

    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant?) async throws {
        #expect(file.deletingPathExtension().lastPathComponent == libraryID.uuidString)
        #expect(try Data(contentsOf: file) == original)
        #expect(!prepared.isEmpty)
        if let predecessor {
            guard predecessor == identity, let deadline, clock < deadline else { throw CancellationError() }
        }
        calls.append("start")
        activeProfileID = libraryID
        let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
        identity = owner
        profileOwnership = .init(libraryID: libraryID, identity: owner)
        active = true
    }

    func stopForQuit(timeout: Duration, expected: TunnelStopTarget?) async -> String? {
        #expect(expected == stopTarget)
        calls.append("manual")
        active = false
        activeProfileID = nil
        onManualStop()
        return nil
    }
}

@Test(arguments: ["success", "failure", "missing", "changed", "cancel", "deadline", "late",
                  "legacy", "unknown", "replacement", "recovery", "manual", "staleStatus", "staleAck"])
@MainActor func vpnSwitchPreservesIntentAndRequiresCleanup(scenario: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let fixture = TunnelFixture()
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         vpn: fixture, now: { fixture.clock })
    let document = try ConfigDocument.new(name: "Twin", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388")
    let a = try await library.add(document)
    let b = try await library.add(document)
    let file = await library.file(for: b.id)
    await model.load()
    fixture.activeProfileID = a.id
    fixture.profileOwnership = .init(libraryID: a.id, identity: try #require(fixture.identity))
    #expect(!model.canDelete(a.id))
    model.selectedID = b.id
    model.editingProfile = true
    #expect(!model.canAdd)
    #expect(model.action(for: b.id) == nil)
    model.editingProfile = false
    model.alertMessage = "Alert"
    #expect(!model.canAdd)
    #expect(model.action(for: b.id) == nil)
    model.alertMessage = nil
    #expect(fixture.calls.isEmpty)
    if scenario == "legacy" {
        fixture.activeProfileID = nil
        fixture.identity = nil
        #expect(model.action(for: b.id) == nil)
        model.performVPNAction(for: nil)
        await model.vpnCommand?.value
        #expect(fixture.calls == ["manual"])
        return
    }
    if scenario == "unknown" { fixture.identity = nil }
    fixture.onStop = { [weak model, unowned fixture] in
        switch scenario {
        case "staleStatus": fixture.disconnected = false
        case "staleAck":
            let old = try #require(fixture.identity)
            fixture.identity = .init(profileID: old.profileID, attemptID: UUID(), instanceID: old.instanceID)
        case "failure": throw CocoaError(.fileReadUnknown)
        case "missing": try FileManager.default.removeItem(at: file)
        case "changed": try Data("changed".utf8).write(to: file)
        case "deadline": fixture.clock += .seconds(15)
        case "late": fixture.clock += .seconds(16)
        case "manual":
            model?.performVPNAction(for: nil)
            #expect(!Task.isCancelled)
        case "recovery":
            fixture.recoveryReasonKey = "VPN recovery could not be confirmed."
            throw CocoaError(.fileReadUnknown)
        default: break
        }
    }
    model.performVPNAction(for: b.id)
    if scenario != "unknown" {
        #expect(model.menuTargetProfileID == b.id)
        #expect(model.menuCurrentProfileID == a.id)
        #expect(model.menuBarTooltip == "Bimeron — " + model.t("Switching VPN profile…"))
        #expect(model.menuBarEndpoint == nil)
    }
    model.performVPNAction(for: b.id)
    if scenario == "cancel" { await model.cancelVPNCommand() }
    if scenario == "replacement" {
        let old = try #require(fixture.identity)
        fixture.identity = .init(profileID: old.profileID, attemptID: UUID(), instanceID: old.instanceID)
    }
    await model.vpnCommand?.value
    #expect(model.menuTargetProfileID == nil)
    switch scenario {
    case "success":
        #expect(fixture.calls == ["stop", "start"])
        #expect(model.menuCurrentProfileID == b.id)
    case "cancel", "replacement", "unknown": #expect(fixture.calls.isEmpty)
    case "recovery":
        model.recoverVPN()
        await model.vpnCommand?.value
        #expect(model.canRecover)
        fixture.recoverable = true
        model.recoverVPN()
        await model.vpnCommand?.value
        #expect(fixture.calls == ["stop", "recover", "recover"])
        #expect(!model.canRecover)
        model.performVPNAction(for: b.id)
        await model.vpnCommand?.value
        #expect(fixture.calls.last == "start")
    default: #expect(fixture.calls == ["stop"])
    }
}

@Test(arguments: ["bad-bootstrap", "1.1.1.1"])
@MainActor func vpnSwitchRejectsDoHDestinationBeforeStopOrStart(bootstrap: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let fixture = TunnelFixture()
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         vpn: fixture, now: { fixture.clock })
    let document = try ConfigDocument.new(name: "Active", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388")
    let active = try await library.add(document)
    var destination = document
    destination.set("Profile", "Name", "Destination")
    destination.set("Interface", "DoH", "https://dns.example/query")
    destination.set("Interface", "DoHBootstrap", bootstrap)
    let target = try await library.add(destination)
    fixture.identity = .init(profileID: active.id, attemptID: UUID(), instanceID: UUID())
    fixture.activeProfileID = active.id
    await model.load()
    model.selectedID = target.id
    let originalIdentity = fixture.identity

    model.performVPNAction(for: target.id)
    let command = try #require(model.vpnCommand)
    await command.value

    #expect(model.commandErrorKey != nil)
    #expect(fixture.calls.isEmpty)
    #expect(fixture.active)
    #expect(fixture.identity == originalIdentity)
    #expect(model.activeID == active.id)
}

@Test @MainActor func profileOrderWarningPreservesCommittedProfile() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let model = AppModel(library: ProfileLibrary(directory: root), coreCLI: nil, defaults: settings.defaults)
    try FileManager.default.createDirectory(at: root.appending(path: "order.json"), withIntermediateDirectories: true)
    #expect(await model.add(name: "Twin", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388"))
    #expect(model.alertMessage == model.t("Profile added, but its list order could not be saved"))
    #expect(model.profiles.count == 1)
    #expect(!model.canAdd)
}

@Test(arguments: ["success", "before", "during", "late", "unreachable"])
@MainActor func vpnSwitchQuitDoesNotFollowAReplacement(scenario: String) async throws {
    let settings = try IsolatedAppSettings()
    let fixture = TunnelFixture()
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, vpn: fixture, now: { fixture.clock })
    let original = try #require(fixture.stopTarget)
    let id = try #require(fixture.identity)
    let replacement = TunnelIdentity(profileID: id.profileID, attemptID: UUID(), instanceID: id.instanceID)
    if scenario == "before" { fixture.identity = replacement }
    fixture.onManualStop = { [unowned fixture] in
        switch scenario {
        case "during":
            fixture.active = true
            fixture.identity = replacement
        case "late": fixture.clock += .seconds(15)
        case "unreachable": fixture.reachable = false
        default: break
        }
    }
    let deadline = fixture.clock + .seconds(15)
    let result = await QuitDecision.resolve(.disconnect) {
        await model.stopVPN(expected: original, deadline: deadline)
    }
    #expect((result == .terminate) == (scenario == "success"))
    #expect(fixture.calls == (scenario == "before" ? [] : ["manual"]))
}

@Test @MainActor func vpnSwitchDeadlineBlocksPreflightBeforeReadingMissingFile() async throws {
    let profile = StoredProfile(document: try ConfigDocument.new(name: "Twin", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388"))
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    await #expect(throws: TunnelBarrierError.self) {
        try await VPNTarget(profile: profile, file: file, deadline: .init(end: .now))
    }
}

@Test @MainActor func vpnSwitchStaleMenuDoesNotStopANewAttempt() async throws {
    let settings = try IsolatedAppSettings()
    let fixture = TunnelFixture()
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, vpn: fixture)
    let menu = MenuBarContent(model: model)
    let stop = try #require(menu.vpnCommand(for: nil))
    let owner = try #require(fixture.identity)
    fixture.identity = .init(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID)
    stop()
    #expect(model.vpnCommand == nil)
    #expect(fixture.calls.isEmpty)
    let currentStop = try #require(menu.vpnCommand(for: nil))
    currentStop()
    currentStop()
    await model.vpnCommand?.value
    #expect(fixture.calls == ["manual"])
    fixture.recoveryReasonKey = "Recovery required"
    model.alertMessage = "Alert"
    #expect(!model.canRecover)
    #expect(model.action(for: nil) == nil)
}

@Test @MainActor func staleMenuCancelDoesNotCancelReplacementSwitch() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: directory)
    let target = try await library.add(ConfigDocument.new(name: "Fixture", key: "socks5://localhost:1080"))
    let vpn = TunnelFixture()
    vpn.activeProfileID = UUID()
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults, vpn: vpn)
    await model.load()

    let menu = MenuBarContent(model: model)
    model.performVPNAction(for: target.id)
    let first = try #require(model.action(for: nil))
    let staleCancel = try #require(menu.vpnCommand(for: nil))
    staleCancel()
    await model.vpnCommand?.value

    model.performVPNAction(for: target.id)
    let second = try #require(model.action(for: nil))
    #expect(first != second)
    staleCancel()
    #expect(model.action(for: nil) == second)
    let currentCancel = try #require(menu.vpnCommand(for: nil))
    currentCancel()
    await model.vpnCommand?.value
    #expect(vpn.calls.isEmpty)
}

@Test @MainActor func vpnSwitchQuitPreservesReservedManualStop() async throws {
    let settings = try IsolatedAppSettings()
    let fixture = TunnelFixture()
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, vpn: fixture)
    model.performVPNAction(for: nil)
    model.quitting = true
    await model.cancelVPNCommand()
    #expect(fixture.calls == ["manual"])
    #expect(!fixture.active)
    #expect(model.vpnCommand == nil)
}

@Test(arguments: ["none", "before", "afterDispatch"])
@MainActor func autoConnectUsesSharedCommandAndRespectsManualStop(stop: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let document = try ConfigDocument.new(name: "Launch fixture", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388")
    let target = try await library.add(document)
    let preferences = LaunchPreferences(autoConnect: true, profileID: target.id)
    settings.defaults.set(try JSONEncoder().encode(preferences), forKey: "launchPreferences")
    let vpn = TunnelFixture()
    vpn.active = false
    vpn.identity = nil
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults, vpn: vpn,
                         launchReadiness: { (.cleanlyDisconnected, true, true) }, now: { vpn.clock })
    if stop == "before" { model.performVPNAction(for: nil) }
    await model.load()
    if stop == "afterDispatch" {
        #expect(model.vpnCommand != nil)
        if case .cancelSwitch = model.action(for: nil) {} else { Issue.record("Expected Cancel for pending autostart") }
        model.performVPNAction(for: nil)
    }
    await model.vpnCommand?.value
    #expect(vpn.calls == (stop == "none" ? ["start"] : []))
    #expect(model.selectedID == nil)
}

@Test @MainActor func languageConfirmationPreservesSelectionAndActiveVPN() throws {
    let settings = try IsolatedAppSettings()
    let vpn = TunnelFixture()
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, preferredLanguages: ["en"], vpn: vpn)
    let selected = UUID()
    model.selectedID = selected
    model.page = .settings
    model.proposeLanguage("ru")
    #expect(model.pendingLanguage == "ru")
    #expect(model.language == "en")
    model.resolveLanguageChange(apply: false)
    #expect(model.pendingLanguage == nil)
    #expect(settings.defaults.string(forKey: "language") == nil)
    model.proposeLanguage("ru")
    model.resolveLanguageChange(apply: true)
    #expect(model.language == "ru")
    #expect(settings.defaults.string(forKey: "language") == "ru")
    #expect(model.selectedID == selected && model.page == .settings)
    #expect(vpn.active && vpn.calls.isEmpty)
}


@Test(arguments: ["missing", "cancel", "changedOnRefresh", "changedOnConfirm", "success", "failure"])
@MainActor func recoveryConfirmationReportsOnlyTheConfirmedAttempt(scenario: String) async throws {
    let settings = try IsolatedAppSettings()
    let fixture = TunnelFixture()
    fixture.recoveryReasonKey = "Recovery required."
    let original = try #require(fixture.stopTarget)
    var effects: [TunnelStopTarget] = []
    let connection = CoreConnection(recoveryFixture: (original, .seconds(2), { target in
        effects.append(target)
        if scenario == "failure" { throw TunnelBarrierError.unconfirmed }
    }))
    let model = AppModel(library: ProfileLibrary(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)),
                         coreCLI: nil, defaults: settings.defaults, connection: connection,
                         vpn: fixture, now: { fixture.clock })
    let replaced = TunnelStopTarget(configurationID: original.configurationID,
                                    identity: .init(profileID: UUID(), attemptID: UUID(), instanceID: UUID()))
    var current: TunnelStopTarget? = scenario == "missing" ? nil : original
    var confirmations = 0

    await model.confirmVPNRecovery(current: { current }, refresh: {
        if scenario == "changedOnRefresh" { current = replaced }
    }, confirm: {
        confirmations += 1
        if scenario == "changedOnConfirm" { current = replaced }
        return scenario != "cancel"
    })
    await model.vpnCommand?.value

    #expect(confirmations == (["missing", "changedOnRefresh"].contains(scenario) ? 0 : 1))
    #expect(effects == (["success", "failure"].contains(scenario) ? [original] : []))
    switch scenario {
    case "cancel":
        #expect(model.alertMessage == nil)
    case "missing":
        #expect(model.alertMessage == model.t("VPN recovery is unavailable because the current tunnel could not be verified."))
    case "success":
        #expect(model.alertMessage == model.t("VPN recovery verified."))
        #expect(model.alertTitle == model.t("VPN Recovery"))
    case "failure":
        #expect(model.alertMessage == model.t("Waiting for VPN cleanup confirmation. Check the tunnel status before retrying."))
        #expect(model.alertTitle == model.t("Error"))
    default:
        #expect(model.alertMessage == model.t("Tunnel status changed. Check again."))
    }
}


@Test @MainActor func recoveryConnectionRejectsStaleTargetAndBoundsTheCommand() async {
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let current = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    let stale = TunnelStopTarget(configurationID: current.configurationID,
                                 identity: .init(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID))
    var calls: [TunnelStopTarget] = []
    let connection = CoreConnection(recoveryFixture: (current, .milliseconds(50), { target in
        calls.append(target)
        try await Task.sleep(for: .seconds(5))
    }))
    await #expect(throws: TunnelBarrierError.self) {
        try await connection.recoverVPN(expected: stale)
    }
    #expect(calls.isEmpty)
    await #expect(throws: TunnelBarrierError.self) {
        try await connection.recoverVPN(expected: current)
    }
    #expect(calls == [current])
    #expect(!connection.busy)
}

@Test @MainActor func quitCancellationPreservesRetryOnlyBeforeTransportDispatch() async throws {
    let settings = try IsolatedAppSettings()
    let transport = TunnelFixture()
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, vpn: transport)
    let next = ISO8601DateFormatter().string(from: .now.addingTimeInterval(60))
    let json = """
    {"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"retry_now":true,"event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"},"ReconnectPhase":"waiting","NextAttemptAt":"\(next)"}}}}
    """
    let snapshot = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
    let result = try #require(snapshot.acceptedResult)
    let reply = try #require(result.recovery)
    let tunnel = try #require(transport.identity)
    let target = result.retryTarget(tunnel: tunnel)
    transport.retryTarget = try #require(target)
    model.launchCoordinator.recovery.bind(reply.identity)
    model.launchCoordinator.recovery.update(reply, now: .now, supportsRetry: true)
    let displayed = try #require(model.retryTarget)
    let retry = try #require(model.retryNowCommand())

    let (checking, checkingSignal) = AsyncStream.makeStream(of: Void.self)
    let (releaseCheck, checkGate) = AsyncStream.makeStream(of: Void.self)
    transport.beforeRetryDispatch = {
        checkingSignal.yield(())
        try await waitForRetryFixture(releaseCheck)
    }
    retry()
    let first = try #require(model.retryTask)
    try await waitForRetryFixture(checking)
    model.quitting = true
    model.cancelRetry()
    model.quitting = false
    checkGate.yield(())
    await first.value
    #expect(transport.calls.isEmpty)
    #expect(model.retryTarget == displayed)

    transport.beforeRetryDispatch = {}
    let (dispatched, dispatchSignal) = AsyncStream.makeStream(of: Void.self)
    let (releaseReply, replyGate) = AsyncStream.makeStream(of: Void.self)
    transport.afterRetryDispatch = {
        dispatchSignal.yield(())
        try await waitForRetryFixture(releaseReply)
    }
    retry()
    let second = try #require(model.retryTask)
    try await waitForRetryFixture(dispatched)
    retry()
    model.quitting = true
    model.cancelRetry()
    model.quitting = false
    replyGate.yield(())
    await second.value
    model.launchCoordinator.recovery.update(reply, now: .now, supportsRetry: true)
    retry()
    #expect(model.retryTarget == nil)
    #expect(model.retryTask == nil)
    #expect(transport.calls == ["retry"])
}


private func waitForRetryFixture(_ stream: AsyncStream<Void>) async throws {
    let signalled = await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next() != nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            return false
        }
        let signalled = await group.next() ?? false
        group.cancelAll()
        return signalled
    }
    guard signalled else { throw TunnelBarrierError.unconfirmed }
}

@Test @MainActor func disconnectedRecoveryCancelsAConnectedNoticeInFlight() async throws {
    let settings = try IsolatedAppSettings()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("The fixture must not contact the daemon")
        throw DaemonError.unavailable
    }), launch: { Issue.record("The fixture must not launch Core") })
    let (removedSignal, notifyRemoval) = AsyncStream.makeStream(of: Void.self)
    let (disconnectedSignal, notifyDisconnection) = AsyncStream.makeStream(of: Void.self)
    defer {
        notifyRemoval.finish()
        notifyDisconnection.finish()
    }

    var stopped: () -> Void = { Issue.record("The app fixture was not configured") }
    var connectedID: String?
    var removed: [String] = []
    let adapter = VPNNotificationAdapter(
        authorize: { Issue.record("The fixture must not request permission"); return false },
        submit: { request in
            if request.content.categoryIdentifier == VPNNotice.connected.rawValue {
                connectedID = request.identifier
                stopped()
            } else if request.content.categoryIdentifier == VPNNotice.disconnected.rawValue {
                notifyDisconnection.yield(())
            } else {
                Issue.record("Unexpected notice")
            }
        },
        remove: { id in
            removed.append(id)
            notifyRemoval.yield(())
        }
    )
    let model = AppModel(library: ProfileLibrary(directory: directory), coreCLI: nil,
                         defaults: settings.defaults, connection: connection,
                         deliverNotice: { event in await adapter.deliver(event) { $0 } })
    stopped = { model.refreshRecovery(nil, terminalEvent: .disconnected) }
    await model.launchCoordinator.services.readNotifications(true) { true }

    let json = """
    {"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"event_drops":0,"snapshot":{"status":{"State":"connected","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"}}}}}
    """
    let snapshot = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
    let reply = try #require(snapshot.acceptedResult?.recovery)
    model.refreshRecovery(reply, terminalEvent: nil)
    try await waitForRetryFixture(removedSignal)
    try await waitForRetryFixture(disconnectedSignal)
    let cancelledID = try #require(connectedID)
    #expect(removed == [cancelledID])
    await model.launchCoordinator.services.post(.connected, attempt: reply.identity) { _ in
        Issue.record("Disconnected session accepted a connected notice")
        return false
    }
}
