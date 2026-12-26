import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@MainActor private final class SettingsVPNFixture: VPNCommands {
    var retryTarget: PacketTunnelRetryTarget? { nil }
    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws {
        Issue.record("Rendering must not send Retry")
        throw TunnelBarrierError.unconfirmed
    }

    let activeProfileID: UUID?
    var active: Bool { activeProfileID != nil }
    var stopTarget: TunnelStopTarget? { nil }
    let state: LifecycleState
    let identity: TunnelIdentity?
    var recoveryReasonKey: String? { nil }
    var canStart: Bool { !active }
    var canStop: Bool { active }
    var reachable: Bool { true }
    var usesPacketTunnel: Bool { true }

    init(activeProfileID: UUID?, state: LifecycleState, confirmed: Bool = false) {
        self.activeProfileID = activeProfileID
        self.state = state
        identity = confirmed ? TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID()) : nil
    }
    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws {
        Issue.record("Rendering must not stop VPN")
    }
    func recoverVPN() async throws { Issue.record("Rendering must not recover VPN") }
    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant?) async throws {
        Issue.record("Rendering must not start VPN")
    }
    func stopForQuit(timeout: Duration, expected: TunnelStopTarget?) async -> String? {
        Issue.record("Rendering must not stop VPN")
        return nil
    }
}

@Test(arguments: ["en", "ru"], ["settings", "auto", "login-approval", "unavailable", "running", "reconnecting", "language-applied"])
@MainActor func renderA12LightSettings(language: String, scenario: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let atlas = try await library.add(ConfigDocument.new(name: "Atlas", key: "socks5://127.0.0.1:1080"))
    _ = try await library.add(ConfigDocument.new(name: "Beacon", key: "socks5://127.0.0.1:1081"))
    let state: LifecycleState = switch scenario {
    case "running": .connected
    case "reconnecting": .reconnecting
    default: .stopped
    }
    let vpn = SettingsVPNFixture(activeProfileID: state == .stopped ? nil : atlas.id,
                                 state: state, confirmed: state == .connected)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let originalLanguage = scenario == "language-applied" ? (language == "en" ? "ru" : "en") : language
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: [originalLanguage], connection: connection, vpn: vpn,
                         applyLoginRegistration: { _ in Issue.record("Rendering must not register login"); return .disabled },
                         authorizeNotifications: { Issue.record("Rendering must not request authorization"); return false })
    await model.load(selecting: atlas.id)
    model.page = .settings
    model.launchPreferences.autoConnect = ["auto", "login-approval", "unavailable"].contains(scenario)
    if scenario != "settings" {
        model.launchPreferences.profileID = scenario == "unavailable" ? UUID() : atlas.id
    }
    model.launchCoordinator.services.readLogin {
        switch scenario {
        case "auto": .enabled
        case "login-approval": .requiresApproval
        default: .disabled
        }
    }
    await model.launchCoordinator.services.readNotifications(scenario != "settings") { true }
    if scenario == "language-applied" {
        model.proposeLanguage(language)
        model.resolveLanguageChange(apply: false)
        #expect(model.language == originalLanguage)
        model.proposeLanguage(language)
        model.resolveLanguageChange(apply: true)
    }
    #expect(model.language == language)
    #expect(model.selectedID == atlas.id && model.vpnCommand == nil)
    let expectedStatus: AppModel.SettingsVPNStatus? = switch state {
    case .connected: .connected
    case .reconnecting: .reconnecting
    default: nil
    }
    #expect(model.settingsVPNStatus == expectedStatus)
    if scenario == "unavailable", let id = model.launchPreferences.profileID {
        #expect(model.launchPreferences.target(in: Set(model.autoConnectProfiles.map(\.id))) == .unavailable(id))
    }

    let size = NSSize(width: 665, height: 628)
    let content = SettingsView(model: model, quit: { Issue.record("Rendering must not quit") })
        .frame(width: size.width, height: size.height)
        .background(AppPalette.canvas(.light))
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: language))
    let host = NSHostingView(rootView: content)
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= Int(size.width) && bitmap.pixelsHigh >= Int(size.height))
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A12_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "a12-light-\(language)-\(scenario).png"), options: .atomic)
    }
}

@Test @MainActor func settingsVPNStatusRequiresConfirmedConnection() throws {
    let settings = try IsolatedAppSettings()
    let profile = UUID()
    let cases: [(LifecycleState, UUID?, Bool, AppModel.SettingsVPNStatus?)] = [
        (.connected, profile, true, .connected),
        (.connected, profile, false, nil),
        (.connected, nil, true, nil),
        (.starting, nil, false, .connecting),
        (.connecting, profile, false, .connecting),
        (.reconnecting, profile, true, .reconnecting),
        (.stopping, profile, true, .stopping),
        (.unknown, profile, true, nil),
        (.failed, profile, true, nil)
    ]
    for (state, activeID, confirmed, expected) in cases {
        let vpn = SettingsVPNFixture(activeProfileID: activeID, state: state, confirmed: confirmed)
        let model = try isolatedActionModel(settings: settings, vpn: vpn)
        #expect(model.settingsVPNStatus == expected)
    }
}
