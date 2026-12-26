import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["01-empty", "02-populated", "03-selected", "04-connecting",
                  "05-connected", "06-disconnecting", "07-retry", "08-unavailable",
                  "05-connected-other-selected"], ["ru", "en"])
@MainActor func renderA01LightProfiles(scenario: String, language: String) async throws {
    let empty = scenario == "01-empty" || scenario == "08-unavailable"
    guard language == "ru" || (empty && ProcessInfo.processInfo.environment["BIMERON_A01_RENDER_DIR"] != nil) else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    if !empty {
        for name in ["Atlas", "Beacon"].prefix(["03-selected", "04-connecting"].contains(scenario) ? 1 : 2) {
            _ = try await library.add(ConfigDocument.new(name: name, key: "socks5://192.0.2.1:1080"))
        }
    }

    let state: String
    switch scenario.prefix(2) {
    case "04": state = "connecting"
    case "05": state = "connected"
    case "06": state = "stopping"
    case "07": state = "reconnecting"
    default: state = "disconnected"
    }
    let active = state != "disconnected"
    let activeName = ["04-connecting", "07-retry"].contains(scenario) ? "Atlas" : "Beacon"
    let connection = CoreConnection(client: DaemonClient(exchange: { request in
        if scenario == "08-unavailable" { throw DaemonError.unavailable }
        #expect(["hello", "status", "events"].contains(request.command))
        let payload: [String: Any] = [
            "version": 1, "id": request.id, "instance": "render-fixture",
            "daemon_session_guards": true,
            "status": ["State": state, "Session": [
                "id": "fixture-session", "active": active, "profile_name": activeName
            ]]
        ]
        return try DaemonProtocol.decode(JSONSerialization.data(withJSONObject: payload) + Data([10]),
                                         request: request)
    }), launch: { Issue.record("Rendering must not launch Core") })
    let targets = RenderVPNTargets(reachable: scenario != "08-unavailable",
                                   canDisconnect: state == "connected" || state == "reconnecting")
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: [language], connection: connection, vpn: targets)
    await model.load()
    try #require(!connection.usesPacketTunnel)
    await connection.refresh()
    #expect(connection.statusKey == [
        "disconnected": "Not connected",
        "connecting": "Core: connecting", "connected": "Core: connected",
        "stopping": "Core: stopping; cleanup pending", "reconnecting": "Core: reconnecting"
    ][state])
    if active {
        targets.activeProfileID = try #require(model.profiles.first { $0.document.name == activeName }?.id)
        targets.identity = .init(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    }
    if ["03-selected", "04-connecting", "07-retry", "05-connected-other-selected"].contains(scenario) {
        model.selectedID = try #require(model.profiles.first { $0.document.name == "Atlas" }?.id)
    } else {
        model.selectedID = targets.activeProfileID
    }

    let size = NSSize(width: 640, height: 600)
    let profilesView = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {})
    let profiles = profilesView
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: profiles)
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A01_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try png.write(to: directory.appending(path: "a01-light-\(scenario)\(language == "ru" ? "" : "-en").png"), options: .atomic)
        if !model.profiles.isEmpty {
            let rowSize = NSSize(width: 580, height: 64 * model.profiles.count)
            let rows = VStack(spacing: 0) {
                ForEach(model.profiles) { profile in profilesView.row(profile) }
            }
            .frame(width: rowSize.width, height: rowSize.height)
            .background(.white)
            .environment(\.colorScheme, .light)
            let rowHost = NSHostingView(rootView: rows)
            rowHost.appearance = NSAppearance(named: .aqua)
            rowHost.frame = NSRect(origin: .zero, size: rowSize)
            rowHost.layoutSubtreeIfNeeded()
            let rowBitmap = try #require(rowHost.bitmapImageRepForCachingDisplay(in: rowHost.bounds))
            rowHost.cacheDisplay(in: rowHost.bounds, to: rowBitmap)
            let rowPNG = try #require(rowBitmap.representation(using: .png, properties: [:]))
            try rowPNG.write(to: directory.appending(path: "a01-row-component-\(scenario).png"), options: .atomic)
        }
    }
    #expect(model.vpnCommand == nil)
}

@MainActor private final class RenderVPNTargets: VPNCommands {
    var retryTarget: PacketTunnelRetryTarget? { nil }
    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws {
        Issue.record("Rendering must not send Retry")
        throw TunnelBarrierError.unconfirmed
    }

    var activeProfileID: UUID?
    var stopTarget: TunnelStopTarget? {
        activeProfileID.map { .init(configurationID: $0.uuidString, identity: identity) }
    }
    var active: Bool { activeProfileID != nil }
    var identity: TunnelIdentity?
    let recoveryReasonKey: String? = nil
    var canStart: Bool { !active }
    var canStop: Bool { active && canDisconnect }
    let reachable: Bool
    private let canDisconnect: Bool

    init(reachable: Bool, canDisconnect: Bool) {
        self.reachable = reachable
        self.canDisconnect = canDisconnect
    }

    let usesPacketTunnel = true

    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws {
        Issue.record("Rendering must not stop a tunnel")
    }

    func recoverVPN() async throws {
        Issue.record("Rendering must not recover a tunnel")
    }

    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant?) async throws {
        Issue.record("Rendering must not start a tunnel")
    }

    func stopForQuit(timeout: Duration, expected: TunnelStopTarget?) async -> String? {
        Issue.record("Rendering must not stop a tunnel")
        return nil
    }
}
