import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [221, 222, 223, 225, 226, 227, 228, 229, 230, 231, 232, 233], ["en", "ru"])
@MainActor func vis101MenuWindow(frame: Int, language: String) async throws {
    let fixture = try await VIS101MenuFixture(frame: frame, language: language)
    defer { fixture.removeProfiles() }
    let model = fixture.model
    let menu = MenuBarContent(model: model)
    if frame == 225 || frame == 228 {
        let target = try #require(frame == 225 ? model.profiles.first?.id : model.menuCurrentProfileID)
        let command = try #require(menu.vpnCommand(for: target))
        command()
        #expect(model.menuTransitionKey == (frame == 225 ? "Switching VPN profile…" : "Core: stopping; cleanup pending"))
    }
    defer { model.vpnCommand?.cancel() }

    if [231, 232, 233].contains(frame) {
        let tooltip = model.menuBarTooltip
        let key = frame == 231 ? "Core: connection failed" : frame == 232 ? "Core: connected" : "Not connected"
        #expect(tooltip == "Bimeron — " + model.t(key))
        let label = Text(verbatim: tooltip).padding(10)
        try vis101Capture(label, size: NSSize(width: 440, height: 55),
                          filename: "a13-vis101-\(frame)-\(language)-tooltip-text.png", tooltip: tooltip)
    } else {
        let statusKey: String = switch frame {
        case 221, 222: "Not connected"
        case 223: "Core: connected"
        case 225: "Switching VPN profile…"
        case 226: "Core: connecting"
        case 227: "Core: reconnecting"
        case 228, 229: "Core: stopping; cleanup pending"
        default: "Core: connection failed"
        }
        let summary = menu.connectionSummary
        #expect(summary.status == model.t("Status") + ": " + model.t(statusKey))
        #expect(summary.traffic == model.t("Traffic") + ": —")
        let labels = menu.visibleProfiles.map { menu.profileLabel(for: $0) }
        if frame == 221 {
            #expect(labels.isEmpty)
        } else {
            let targetSuffix = " · " + model.t("Target profile")
            let atlas = frame == 225 ? "Atlas" + targetSuffix : "Atlas"
            let beacon = frame == 226 ? "Beacon" + targetSuffix : "Beacon"
            #expect(labels.map { $0.title } == [atlas, beacon])
            #expect(labels.filter { $0.checked }.count == ([222, 226].contains(frame) ? 0 : 1))
        }
        #expect((menu.retryCommand != nil) == (frame == 227))
        if frame == 227 { #expect(summary.attempt == model.t("Attempt") + " 2" && summary.wait != nil) }
        if frame == 229 {
            for profile in menu.visibleProfiles { #expect(menu.vpnCommand(for: profile.id) == nil) }
        }
        let content = VStack(alignment: .leading) { menu }.padding()
        try vis101Capture(content, size: NSSize(width: 440, height: 330),
                          filename: "a13-vis101-\(frame)-\(language)-menu-content.png")
    }
    model.vpnCommand?.cancel()
    await model.vpnCommand?.value
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101MenuActionRejectsStaleAndDuplicateClicks(language: String) async throws {
    let fixture = try await VIS101MenuFixture(frame: 223, language: language)
    defer { fixture.removeProfiles() }
    let model = fixture.model
    let id = try #require(model.menuCurrentProfileID)
    let menu = MenuBarContent(model: model)
    let stale = try #require(menu.vpnCommand(for: id))
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    fixture.vpn.identity = owner
    fixture.vpn.profileOwnership = .init(libraryID: id, identity: owner)

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    let staleAction = VIS101Action(stale)
    let button = NSButton(title: model.t("Disconnect"), target: staleAction, action: #selector(VIS101Action.invoke))
    window.contentView = button
    button.performClick(nil)
    #expect(model.vpnCommand == nil)
    #expect(fixture.vpn.calls.isEmpty)

    let current = try #require(menu.vpnCommand(for: id))
    let currentAction = VIS101Action(current)
    button.target = currentAction
    button.performClick(nil)
    button.performClick(nil)
    await model.vpnCommand?.value
    #expect(fixture.vpn.calls == ["manual"])
    #expect(!window.isVisible && !window.isKeyWindow)
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101RetryNowDispatchesOnce(language: String) async throws {
    let fixture = try await VIS101MenuFixture(frame: 227, language: language)
    defer { fixture.removeProfiles() }
    let retry = try #require(fixture.model.retryNowCommand())
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                          styleMask: [.borderless], backing: .buffered, defer: true)
    let target = VIS101Action(retry)
    let button = NSButton(title: fixture.model.t("Retry Now"), target: target, action: #selector(VIS101Action.invoke))
    window.contentView = button
    button.performClick(nil)
    button.performClick(nil)
    await fixture.model.retryTask?.value
    #expect(fixture.vpn.calls == ["retry"])
    #expect(fixture.model.retryNowCommand() == nil)
    #expect(!window.isVisible && !window.isKeyWindow)
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101MenuPreparationFailureDoesNotStartTunnel(language: String) async throws {
    let fixture = try await VIS101MenuFixture(frame: 224, language: language)
    defer { fixture.removeProfiles() }
    let model = fixture.model
    let profile = try #require(model.profiles.first)
    let command = try #require(MenuBarContent(model: model).vpnCommand(for: profile.id))
    let source = await model.library.file(for: profile.id)
    try FileManager.default.removeItem(at: source)

    command()
    await model.vpnCommand?.value
    let key = "Cannot connect. Check the profile and VPN status."
    #expect(model.commandErrorKey == key)
    #expect(model.t(key) != key || language == "en")
    #expect(fixture.vpn.calls.isEmpty)
    #expect(!fixture.vpn.active)

    try vis101Capture(VStack(alignment: .leading) { MenuBarContent(model: model) }.padding(),
                      size: NSSize(width: 440, height: 330),
                      filename: "a13-vis101-224-\(language)-preparation-failure.png")
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101ConfirmedMenuStopRoutesDisconnectedNoticeToProfiles(language: String) async throws {
    var received: [VPNNotice] = []
    let fixture = try await VIS101MenuFixture(frame: 223, language: language, deliverNotice: { notice in
        if notice == .disconnected { received.append(notice) }
        return true
    })
    defer { fixture.removeProfiles() }
    let model = fixture.model
    let snapshot = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data("""
        {"version":1,"result":{"instance":"fixture","session":"session","attempt":1,"event_drops":0,
        "snapshot":{"status":{"State":"connected","Attempt":1,
        "Session":{"id":"session","active":true,"mode":"vpn"}}}}}
        """.utf8))
    let reply = try #require(snapshot.acceptedResult?.recovery)
    model.refreshRecovery(reply, terminalEvent: nil)
    await model.launchCoordinator.services.readNotifications(true) { true }

    let id = try #require(model.menuCurrentProfileID)
    let stop = try #require(MenuBarContent(model: model).vpnCommand(for: id))
    stop()
    await model.vpnCommand?.value
    #expect(fixture.vpn.calls == ["manual"])
    #expect(!fixture.vpn.active && model.commandErrorKey == nil)
    #expect(received.isEmpty)

    // The test supplies the terminal observation that normally arrives from the provider.
    model.refreshRecovery(nil, terminalEvent: .disconnected)
    model.refreshRecovery(nil, terminalEvent: .disconnected)
    for _ in 0..<100 where received.isEmpty {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(received == [.disconnected])
    let notice = try #require(received.first)
    model.page = .log
    LaunchServices.open(notice.rawValue) { model.page = $0 }
    #expect(model.page == .profiles)
}

@MainActor private final class VIS101Action: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}

@MainActor private func vis101Capture<Content: View>(_ contents: Content, size: NSSize,
                                                     filename: String, tooltip: String? = nil) throws {
    let frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    let host = NSHostingView(rootView: contents
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.colorScheme, .light)
        .background(.white))
    host.frame = frame
    host.toolTip = tooltip
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(!png.isEmpty)
    #expect(!window.isVisible && !window.isKeyWindow)
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A13_VIS101_DIR"], !output.isEmpty else { return }
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appending(path: filename), options: .atomic)
}

@MainActor private struct VIS101MenuFixture {
    let directory: URL
    let model: AppModel
    let vpn: TunnelFixture
    private let settings: IsolatedAppSettings

    init(frame: Int, language: String, deliverNotice: ((VPNNotice) async -> Bool)? = nil) async throws {
        try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let settings = try IsolatedAppSettings()
        let library = ProfileLibrary(directory: root)
        if frame != 221 {
            for name in ["Atlas", "Beacon"] {
                _ = try await library.add(ConfigDocument.new(name: name, key: "socks5://127.0.0.1:1080"))
            }
        }
        let state: String = switch frame {
        case 221, 222, 224, 233: "disconnected"
        case 226: "connecting"
        case 227: "reconnecting"
        case 229: "stopping"
        case 230, 231: "failed"
        default: "connected"
        }
        let active = state != "disconnected"
        let connection = CoreConnection(client: DaemonClient(exchange: { request in
            #expect(["hello", "events"].contains(request.command))
            let body: [String: Any] = [
                "version": 1, "id": request.id, "instance": "fixture",
                "daemon_session_guards": true,
                "status": ["State": state, "Session": ["id": "session", "active": active]]
            ]
            return try DaemonProtocol.decode(JSONSerialization.data(withJSONObject: body) + Data([10]),
                                             request: request)
        }), launch: { Issue.record("VIS101 must not launch Core") })
        let vpn = TunnelFixture()
        vpn.active = active
        vpn.stopAllowed = !["stopping", "connecting"].contains(state)
        vpn.state = switch state {
        case "connecting": .connecting
        case "stopping": .stopping
        case "reconnecting": .reconnecting
        case "failed": .failed
        case "disconnected": .stopped
        default: .connected
        }
        let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                             preferredLanguages: [language], connection: connection, vpn: vpn,
                             deliverNotice: deliverNotice, now: { vpn.clock })
        await model.load()
        if active, let id = model.profiles.last?.id, let identity = vpn.identity {
            vpn.activeProfileID = id
            vpn.profileOwnership = .init(libraryID: id, identity: identity)
        }
        await connection.refresh()
        if frame == 227 {
            let next = ISO8601DateFormatter().string(from: .now.addingTimeInterval(60))
            let json = """
            {"version":1,"result":{"instance":"fixture","session":"session","attempt":1,"retry_now":true,
            "event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,
            "Session":{"id":"session","active":true,"mode":"vpn"},"ReconnectPhase":"waiting",
            "ReconnectAttempt":2,"NextAttemptAt":"\(next)"}}}}
            """
            let snapshot = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
            let result = try #require(snapshot.acceptedResult)
            let reply = try #require(result.recovery)
            let tunnel = try #require(vpn.identity)
            vpn.retryTarget = try #require(result.retryTarget(tunnel: tunnel))
            model.launchCoordinator.recovery.bind(reply.identity)
            model.launchCoordinator.recovery.update(reply, now: .now, supportsRetry: true)
        }
        self.directory = root
        self.settings = settings
        self.model = model
        self.vpn = vpn
    }

    func removeProfiles() { try? FileManager.default.removeItem(at: directory) }
}
