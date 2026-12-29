import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func vis101RetryActionConsumesOnlyTheDisplayedBackoff(language: String) async throws {
    let settings = try IsolatedAppSettings()
    let vpn = TunnelFixture()
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let connection = vis101StatusConnection(state: "reconnecting", active: true)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LocalXrayStore(directory: root.appending(path: "xray"))
    let model = AppModel(library: ProfileLibrary(directory: root.appending(path: "profiles")), coreCLI: nil,
                         defaults: settings.defaults, preferredLanguages: [language],
                         connection: connection, vpn: vpn, xrayStore: store)
    await connection.refresh()
    #expect(connection.state == .reconnecting)
    let deadline = ISO8601DateFormatter().string(from: .now.addingTimeInterval(60))
    let bytes = Data("""
    {"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"retry_now":true,
    "event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,
    "Session":{"id":"vpn","active":true,"mode":"vpn"},"ReconnectPhase":"waiting","NextAttemptAt":"\(deadline)"}}}}
    """.utf8)
    let reply = try #require(JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: bytes).acceptedResult)
    let tunnel = try #require(vpn.identity)
    vpn.retryTarget = reply.retryTarget(tunnel: tunnel)
    let recovery = try #require(reply.recovery)
    model.launchCoordinator.recovery.bind(recovery.identity)
    model.launchCoordinator.recovery.update(recovery, now: .now, supportsRetry: true)
    let action = try #require(model.retryNowCommand())
    try captureVIS101Profiles(model, name: "214-retry-before-\(language)")

    action()
    let work = try #require(model.retryTask)
    await work.value
    #expect(vpn.calls == ["retry"])
    #expect(model.retryNowCommand() == nil)
    action()
    #expect(model.retryTask == nil && vpn.calls == ["retry"])
    try captureVIS101Profiles(model, name: "214-retry-consumed-\(language)")
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101StatusRefreshUsesOnlySyntheticStatus(language: String) async throws {
    let settings = try IsolatedAppSettings()
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let connection = vis101StatusConnection(state: "disconnected", active: false)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LocalXrayStore(directory: root.appending(path: "xray"))
    let model = AppModel(library: ProfileLibrary(directory: root.appending(path: "profiles")), coreCLI: nil,
                         defaults: settings.defaults, preferredLanguages: [language],
                         connection: connection, xrayStore: store)
    #expect(!model.canRefreshVPNStatus)
    #expect(model.profilesStatusKey == "Checking VPN status…")
    try captureVIS101Profiles(model, name: "218-status-unknown-\(language)")

    await connection.refresh()
    #expect(connection.state == .stopped)
    #expect(!model.canRefreshVPNStatus)
    try captureVIS101Profiles(model, name: "218-status-resolved-\(language)")
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101InlineRecoveryUsesConfirmationAndExactTarget(language: String) async throws {
    let settings = try IsolatedAppSettings()
    let vpn = TunnelFixture()
    vpn.recoveryReasonKey = "VPN cleanup could not be confirmed."
    let target = try #require(vpn.stopTarget)
    var effects: [TunnelStopTarget] = []
    let connection = CoreConnection(recoveryFixture: (target, .seconds(2), { effects.append($0) }))
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try LocalXrayStore(directory: root.appending(path: "xray"))
    let model = AppModel(library: ProfileLibrary(directory: root.appending(path: "profiles")), coreCLI: nil,
                         defaults: settings.defaults, preferredLanguages: [language],
                         connection: connection, vpn: vpn, xrayStore: store)
    #expect(model.canRecover)
    try captureVIS101Profiles(model, name: "239-inline-recovery-\(language)")

    await model.confirmVPNRecovery(current: { target }, refresh: {}, confirm: { false })
    #expect(effects.isEmpty && model.vpnCommand == nil && model.alertMessage == nil)
    await model.confirmVPNRecovery(current: { target }, refresh: {}, confirm: { true })
    let work = try #require(model.vpnCommand)
    await work.value
    #expect(effects == [target])
    #expect(model.alertMessage == model.t("VPN recovery verified."))
}

@MainActor private func vis101StatusConnection(state: String, active: Bool) -> CoreConnection {
    let revision = CoreConnection.revision
    return CoreConnection(client: DaemonClient(exchange: { request in
        try #require(["hello", "status", "events"].contains(request.command))
        let response: [String: Any] = [
            "version": 1, "id": request.id, "instance": "vis101",
            "daemon_session_guards": true,
            "core": ["revision": revision, "modified": false, "platform": "darwin"],
            "status": ["State": state, "Session": ["id": "fixture", "active": active]]
        ]
        let frame = try JSONSerialization.data(withJSONObject: response) + Data([10])
        return try DaemonProtocol.decode(frame, request: request)
    }, expectedRevision: revision), launch: { Issue.record("Status refresh must not launch Core") })
}

@MainActor private func captureVIS101Profiles(_ model: AppModel, name: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_VIS101_RENDER_DIR"] else { return }
    let frame = NSRect(x: 0, y: 0, width: 720, height: 600)
    let view = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {})
        .frame(width: frame.width, height: frame.height)
        .environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: .aqua)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    #expect(!window.isVisible && !window.isKeyWindow)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: output, isDirectory: true).appending(path: "vis101-\(name).png"))
}
