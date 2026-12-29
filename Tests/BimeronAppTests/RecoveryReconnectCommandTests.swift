import BimeronDaemon
import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@MainActor private final class RecoveryReconnectTransport: VPNCommands {
    struct StartCall {
        let libraryID: UUID
        let original: Data
        let predecessor: TunnelIdentity?
        let deadline: ContinuousClock.Instant?
    }

    let owner: TunnelIdentity
    let connection: CoreConnection
    let usesPacketTunnel = true
    var reachable = true
    private(set) var active = false
    private(set) var activeProfileID: UUID?
    private(set) var calls: [StartCall] = []
    private var record: TunnelAck?
    private var cleanup: PacketTunnelCleanup = .unknown
    var state: LifecycleState { connection.state }
    var identity: TunnelIdentity? { active && record?.state == .active ? owner : nil }
    var stopTarget: TunnelStopTarget? { .init(configurationID: owner.profileID.uuidString, identity: owner) }
    var recoveryReasonKey: String? { connection.recoveryReasonKey }
    var canStart: Bool { connection.canStart }
    var canStop: Bool { connection.canStop }
    var retryTarget: PacketTunnelRetryTarget? { nil }

    init(owner: TunnelIdentity, connection: CoreConnection) {
        self.owner = owner
        self.connection = connection
    }

    func observe(_ record: TunnelAck?, active: Bool = false, previousLibraryID: UUID? = nil,
                 unavailable: Bool = false) throws {
        self.record = record
        self.active = active
        activeProfileID = active ? previousLibraryID : nil
        let data = try record.map { try JSONEncoder().encode($0) }
        let reader = TunnelAckReader { account in
            if unavailable { throw TunnelBarrierError.unconfirmed }
            return account == .current ? data : Data("1".utf8)
        }
        cleanup = reader.cleanup(for: owner, disconnected: !active)
        connection.observePacketCleanup(cleanup, state: active ? .connected : .stopped,
                                        active: active, reachable: reachable, target: stopTarget)
    }

    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant?) async throws {
        calls.append(.init(libraryID: libraryID, original: original, predecessor: predecessor, deadline: deadline))
        #expect(canStart && cleanup == .confirmed && !active)
        #expect(try Data(contentsOf: file) == original)
        #expect(file.deletingPathExtension().lastPathComponent == libraryID.uuidString)
        #expect(!prepared.isEmpty)
        active = true
        activeProfileID = libraryID
        connection.observePacketCleanup(nil, state: .connected, active: true, reachable: true)
    }

    func recoverVPN() async throws { Issue.record("Expected recovery through the confirmed target"); throw TunnelBarrierError.unconfirmed }
    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws {
        Issue.record("Reconnect must not send Retry"); throw TunnelBarrierError.unconfirmed
    }
    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws {
        Issue.record("Reconnect after cleanup must not stop another session"); throw TunnelBarrierError.unconfirmed
    }
    func stopForQuit(timeout: Duration, expected: TunnelStopTarget?) async -> String? {
        Issue.record("Reconnect must not send Quit Stop"); return "unexpected_stop"
    }
}

@Test(arguments: ["en", "ru"].flatMap { language in
    ["same", "other"].flatMap { destination in
        ["lateExact", "timeoutThenExact", "missing", "foreignProfile", "foreignAttempt", "foreignInstance", "active", "noResponse"]
            .map { (language, destination, $0) }
    }
})
@MainActor func recoveryRebootFixtureRequiresExplicitConfirmedReconnect(language: String, destination: String,
                                                                       outcome: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let target = TunnelStopTarget(configurationID: owner.profileID.uuidString, identity: owner)
    var recoveryRequests = 0
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Fixture must not contact a daemon"); throw DaemonError.unavailable
    }), launch: { Issue.record("Fixture must not launch Core") },
    recoveryFixture: (target, outcome == "timeoutThenExact" ? .milliseconds(30) : .seconds(2), { expected in
        #expect(expected == target)
        recoveryRequests += 1
        if outcome == "timeoutThenExact" { try await Task.sleep(for: .seconds(5)) }
        throw TunnelBarrierError.unconfirmed
    }))
    let transport = RecoveryReconnectTransport(owner: owner, connection: connection)
    let library = ProfileLibrary(directory: root)
    let previous = try await library.add(ConfigDocument.new(name: "Previous", key: "socks5://localhost:1080"))
    let other = try await library.add(ConfigDocument.new(name: "Other", key: "socks5://localhost:1081"))
    settings.defaults.set(try JSONEncoder().encode(LaunchPreferences(autoConnect: true, profileID: previous.id)),
                          forKey: "launchPreferences")
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: [language], connection: connection, vpn: transport)
    await model.load()
    let selected = destination == "same" ? previous : other

    // A new GUI fixture reads the persisted v1 record; no previous provider handle is restored.
    let persisted = Data("""
    {"profile_id":"\(owner.profileID)","attempt_id":"\(owner.attemptID)",
     "instance_id":"\(owner.instanceID)","state":"stopping"}
    """.utf8)
    let pending = try JSONDecoder().decode(TunnelAck.self, from: persisted)
    try transport.observe(pending)
    model.observeAutoConnect(tunnel: .cleanupRequired, online: true, awake: true)
    #expect(transport.calls.isEmpty && model.vpnCommand == nil)
    model.selectedID = selected.id
    #expect(model.t(model.profilesStatusKey) == (language == "ru" ? "Требуется восстановление VPN" : "VPN recovery required"))
    #expect(model.t(try #require(model.recoveryReasonKey)) == (language == "ru" ? "Отключение; ожидается очистка" : "Disconnecting; cleanup pending"))
    await model.startSelectedProfile()
    await model.vpnCommand?.value
    #expect(transport.calls.isEmpty)
    var confirmations = 0
    await model.confirmVPNRecovery(current: { transport.stopTarget }, refresh: {}, confirm: {
        confirmations += 1
        return true
    })
    await model.vpnCommand?.value
    #expect(confirmations == 1 && recoveryRequests == 1)
    #expect(model.alertMessage == model.t("Waiting for VPN cleanup confirmation. Check the tunnel status before retrying."))
    #expect(transport.calls.isEmpty)
    // Dismissal and either profile selection cannot manufacture cleanup evidence.
    model.alertMessage = nil
    for profile in [previous, other] {
        model.selectedID = profile.id
        await model.startSelectedProfile()
        await model.vpnCommand?.value
        #expect(transport.calls.isEmpty)
    }
    model.selectedID = selected.id

    let receiptOwner: TunnelIdentity = switch outcome {
    case "foreignProfile": .init(profileID: UUID(), attemptID: owner.attemptID, instanceID: owner.instanceID)
    case "foreignAttempt": .init(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID)
    case "foreignInstance": .init(profileID: owner.profileID, attemptID: owner.attemptID, instanceID: UUID())
    default: owner
    }
    let receipt = TunnelAck(profile_id: receiptOwner.profileID, attempt_id: receiptOwner.attemptID,
                            instance_id: receiptOwner.instanceID, state: .confirmed, reason: nil)
    for _ in 0..<2 {
        try transport.observe(outcome == "missing" ? nil : receipt, active: outcome == "active",
                              previousLibraryID: previous.id, unavailable: outcome == "noResponse")
        model.reconcileRecoveryFailure()
        // Match the monitor's launch-policy callback; cleanup must cancel even a saved auto-connect intent.
        model.observeAutoConnect(tunnel: transport.active ? .occupied : connection.confirmedCleanupTarget == target
                                 ? .cleanlyDisconnected : .cleanupRequired, online: true, awake: true)
        await Task.yield()
        #expect(model.vpnCommand == nil && transport.calls.isEmpty)
    }
    for text in [model.t(model.profilesStatusKey), model.recoveryReasonKey.map(model.t),
                 model.commandErrorKey.map(model.t), model.alertMessage].compactMap({ $0 }) {
        #expect(!text.contains("Core"), "Unexpected implementation name in displayed text: \(text)")
    }
    if ["lateExact", "timeoutThenExact"].contains(outcome) {
        #expect(connection.confirmedCleanupTarget == target)
        #expect(model.recoveryReasonKey == nil && model.commandErrorKey == nil && model.alertMessage == nil)
        #expect(!model.canRecover)
        #expect(model.t(model.profilesStatusKey) == (language == "ru" ? "Не подключено" : "Not connected"))
        #expect(model.action(for: selected.id) == .connect(selected, nil))
        // Observe and reconcile above leave Start untouched; this explicit command must reach it.
        await model.startSelectedProfile()
        await model.vpnCommand?.value
        #expect(transport.calls.count == 1)
        let call = try #require(transport.calls.first)
        #expect(call.libraryID == selected.id && call.original == Data(selected.document.text.utf8))
        #expect(call.predecessor == nil && call.deadline == nil)
        #expect(model.activeID == selected.id && model.commandErrorKey == nil)
        #expect(model.t(model.profilesStatusKey) == (language == "ru" ? "Подключено" : "Connected"))
    } else {
        #expect(connection.confirmedCleanupTarget == nil)
        #expect(model.commandErrorKey != nil)
        await model.startSelectedProfile()
        await model.vpnCommand?.value
        #expect(transport.calls.isEmpty)
    }
}
