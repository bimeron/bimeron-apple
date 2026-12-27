import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@MainActor private final class AckRenderTransport: VPNCommands {
    var retryTarget: PacketTunnelRetryTarget? { nil }
    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws {
        Issue.record("Rendering must not send Retry")
        throw TunnelBarrierError.unconfirmed
    }

    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let usesPacketTunnel = true
    let reachable = true
    var active = true
    var activeProfileID: UUID?
    var identity: TunnelIdentity? { active ? owner : nil }
    var stopTarget: TunnelStopTarget? {
        .init(configurationID: owner.profileID.uuidString, identity: owner)
    }
    let connection: CoreConnection
    init(connection: CoreConnection) { self.connection = connection }

    var cleanup = PacketTunnelCleanup.pending
    var canStart: Bool {
        !active && (cleanup == .confirmed || cleanup == .failed("terminal") || cleanup == .failed("unknown_handle"))
    }
    var canStop: Bool { active }
    var recoveryReasonKey: String? { connection.recoveryReasonKey }

    func observe(_ record: TunnelAck?, disconnected: Bool) throws {
        let data = try record.map { try JSONEncoder().encode($0) }
        let reader = TunnelAckReader { $0 == .current ? data : Data("1".utf8) }
        cleanup = reader.cleanup(for: owner, disconnected: disconnected)
        active = !disconnected
        connection.observePacketCleanup(cleanup, state: disconnected ? .stopped : .stopping,
                                        active: active, reachable: reachable)
        if disconnected { activeProfileID = nil }
    }

    func record(_ state: TunnelAck.State, reason: String? = nil) -> TunnelAck {
        .init(profile_id: owner.profileID, attempt_id: owner.attemptID,
              instance_id: owner.instanceID, state: state, reason: reason)
    }

    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws {
        Issue.record("Rendering must not send Stop")
        throw CancellationError()
    }

    func recoverVPN() async throws {
        Issue.record("Rendering must not request cleanup")
        throw CancellationError()
    }

    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant?) async throws {
        Issue.record("Rendering must not send Start")
        throw CancellationError()
    }

    func stopForQuit(timeout: Duration, expected: TunnelStopTarget?) async -> String? {
        Issue.record("Rendering must not send Quit Stop")
        return "unexpected_stop"
    }
}

@Test @MainActor func ackPresentationSurvivesRecreatingTheLightProfilesHost() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send daemon requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let transport = AckRenderTransport(connection: connection)
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: ["ru"], connection: connection, vpn: transport)
    let a = try await library.add(ConfigDocument.new(name: "Atlas", key: "socks5://localhost:1080"))
    let b = try await library.add(ConfigDocument.new(name: "Beacon", key: "socks5://localhost:1080"))
    await model.load()
    model.selectedID = b.id
    transport.activeProfileID = a.id

    // Each render owns its host. No host exists while the fake provider updates.
    try transport.observe(transport.record(.stopping), disconnected: false)
    #expect(connection.statusKey == "Core: stopping; cleanup pending")
    #expect(model.recoveryReasonKey == nil)
    try renderAckProfiles(model, name: "stopping")
    try transport.observe(transport.record(.stopping), disconnected: true)
    #expect(transport.cleanup == .pending)
    #expect(model.recoveryReasonKey == "Core: stopping; cleanup pending")
    #expect(model.action(for: b.id) == nil)
    try renderAckProfiles(model, name: "pending")

    try transport.observe(transport.record(.failed, reason: "fixture-private-details"), disconnected: true)
    #expect(transport.cleanup == .failed("cleanup_failed"))
    #expect(model.canRecover)
    #expect(model.action(for: b.id) == nil)
    try renderAckProfiles(model, name: "failed-after-return")

    for reason in ["terminal", "unknown_handle"] {
        try transport.observe(transport.record(.failed, reason: reason), disconnected: true)
        #expect(model.recoveryReasonKey == nil)
        #expect(!model.canRecover)
        #expect(model.action(for: b.id) == .connect(b, nil))
    }

    try transport.observe(nil, disconnected: true)
    #expect(transport.cleanup == .unknown)
    #expect(model.recoveryReasonKey == "VPN cleanup could not be confirmed.")
    #expect(model.canRecover)
    #expect(model.action(for: b.id) == nil)
    try renderAckProfiles(model, name: "unknown-after-return")

    try transport.observe(transport.record(.confirmed), disconnected: true)
    #expect(transport.cleanup == .confirmed)
    #expect(model.recoveryReasonKey == nil)
    #expect(!model.canRecover)
    #expect(connection.statusKey == "Not connected")
    #expect(model.vpnCommand == nil)
    try renderAckProfiles(model, name: "confirmed-after-return")
}

@MainActor private func renderAckProfiles(_ model: AppModel, name: String) throws {
    let size = NSSize(width: 720, height: 600)
    let content = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {})
        .frame(width: size.width, height: size.height)
        .background(.white)
        .environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: content)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A01_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try png.write(to: directory.appending(path: "a01-ack-\(name).png"), options: .withoutOverwriting)
    }
}

@Test @MainActor func genericStopFailurePreservesObservedCleanupReason() {
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("State fixture must not send requests")
        throw DaemonError.unavailable
    }))
    connection.observePacketCleanup(.unknown, state: .stopped, active: false, reachable: true)
    connection.observePacketStopFailure()
    #expect(connection.recoveryReasonKey == "VPN cleanup could not be confirmed.")

    connection.observePacketCleanup(.confirmed, state: .stopped, active: false, reachable: true)
    connection.observePacketStopFailure()
    #expect(connection.recoveryReasonKey ==
            "Core could not finish stopping the connection. Check the failure reason and connection status.")
}
