import AppKit
import BimeronDaemon
import BimeronModel
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [2, 3, 4, 5, 6, 7], ["ru", "en"])
@MainActor func profilesWindowListRendersAndTracksSelection(number: Int, language: String) async throws {
    guard language == "ru" || ProcessInfo.processInfo.environment["BIMERON_A02_PROFILES_WINDOW_DIR"] != nil else { return }
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let settings = try IsolatedAppSettings()
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = ProfileLibrary(directory: directory)
    for name in ["Atlas", "Beacon"] {
        _ = try await library.add(ConfigDocument.new(name: name, key: "socks5://192.0.2.1:1080"))
    }

    let state: String
    let status: String
    switch number {
    case 4: (state, status) = ("connecting", "Core: connecting")
    case 5: (state, status) = ("connected", "Core: connected")
    case 6: (state, status) = ("stopping", "Core: stopping; cleanup pending")
    case 7: (state, status) = ("reconnecting", "Core: reconnecting")
    default: (state, status) = ("disconnected", "Not connected")
    }

    let connection = CoreConnection(client: DaemonClient(exchange: { request in
        try #require(["hello", "status", "events"].contains(request.command))
        let payload: [String: Any] = [
            "version": 1, "id": request.id, "instance": "profile-window-fixture",
            "daemon_session_guards": true,
            "status": ["State": state, "Session": [
                "id": "profile-window-session", "active": number >= 4, "profile_name": "Atlas"
            ]]
        ]
        return try DaemonProtocol.decode(JSONSerialization.data(withJSONObject: payload) + Data([10]),
                                         request: request)
    }), launch: { Issue.record("The profile fixture must not launch Core") })
    let vpn = TunnelFixture()
    vpn.active = number >= 4
    vpn.stopAllowed = number == 5 || number == 7
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: [language], connection: connection, vpn: vpn)
    await model.load()
    let atlas = try #require(model.profiles.first { $0.document.name == "Atlas" })
    let beacon = try #require(model.profiles.first { $0.document.name == "Beacon" })
    vpn.activeProfileID = vpn.active ? atlas.id : nil
    model.selectedID = number == 2 ? nil : atlas.id
    try #require(!connection.usesPacketTunnel)
    await connection.refresh()
    #expect(connection.statusKey == status)

    if number == 7 {
        let next = ISO8601DateFormatter().string(from: .now.addingTimeInterval(60))
        let json = """
        {"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"retry_now":true,"event_drops":0,"snapshot":{"status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"},"ReconnectPhase":"waiting","NextAttemptAt":"\(next)"}}}}
        """
        let snapshot = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8))
        let result = try #require(snapshot.acceptedResult)
        let reply = try #require(result.recovery)
        let identity = try #require(vpn.identity)
        vpn.retryTarget = try #require(result.retryTarget(tunnel: identity))
        model.launchCoordinator.recovery.bind(reply.identity)
        model.launchCoordinator.recovery.update(reply, now: .now, supportsRetry: true)
    }
    let retry = model.retryTarget
    #expect((retry != nil) == (number == 7))

    let frame = NSRect(x: 0, y: 0, width: 640, height: 600)
    let host = NSHostingView(rootView: ProfilesView(model: model, add: {
        Issue.record("Unexpected Add")
    }, edit: { _ in
        Issue.record("Unexpected Edit")
    }, remove: {
        Issue.record("Unexpected Remove")
    }).frame(width: frame.width, height: frame.height).environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    func settle() async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
    }

    try await settle()
    #expect(!window.isVisible)
    let table = try #require(profileTable(in: host))
    #expect(table.numberOfRows == 2)
    for index in 0..<2 {
        #expect(table.rowView(atRow: index, makeIfNecessary: false) != nil)
    }
    #expect(table.selectedRow == (number == 2 ? -1 : 0))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A02_PROFILES_WINDOW_DIR"] {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: output).appending(path: "a02-profiles-\(number)\(language == "ru" ? "" : "-en").png"))
    }

    table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    try await settle()
    #expect(model.selectedID == beacon.id)
    table.deselectAll(nil)
    try await settle()
    #expect(model.selectedID == nil)
    #expect(model.activeID == (number >= 4 ? atlas.id : nil))
    #expect(vpn.calls.isEmpty)

    if number == 3 {
        let action = try #require(model.action(for: beacon.id))
        model.performVPNAction(for: beacon.id, displayed: action)
        await model.vpnCommand?.value
        #expect(vpn.calls == ["start"])
        #expect(vpn.activeProfileID == beacon.id)
    } else if number == 5 {
        let action = try #require(model.action(for: nil))
        model.performVPNAction(for: nil, displayed: action)
        await model.vpnCommand?.value
        #expect(vpn.calls == ["manual"])
    } else if number == 6 {
        #expect(model.action(for: nil) == nil)
    } else if let retry {
        vpn.retryTarget = nil
        model.retryNow(displayed: retry)
        #expect(model.retryTask == nil)
        #expect(vpn.calls.isEmpty)

        vpn.retryTarget = retry.target
        model.retryNow(displayed: retry)
        let task = try #require(model.retryTask)
        await task.value
        #expect(vpn.calls == ["retry"])
        #expect(model.retryTarget == nil)
    }
}

@MainActor private func profileTable(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.lazy.compactMap { profileTable(in: $0) }.first
}

@Test(arguments: [-1, 0, 1])
@MainActor func subscriptionGroupsMaterializeInTheNativeProfilesList(profileCount: Int) async throws {
    let settings = try IsolatedAppSettings()
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let profileDirectory = root.appending(path: "profiles")
    if profileCount < 0 {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: profileDirectory)
    }
    let library = ProfileLibrary(directory: profileDirectory)
    if profileCount == 1 {
        _ = try await library.add(ConfigDocument.new(name: "Atlas", key: "socks5://192.0.2.1:1080"))
    }
    let store = try LocalXrayStore(directory: root.appending(path: "xray"))
    let metadata = try SubscriptionMetadata(url: #require(URL(string: "https://example.invalid/groups")),
                                            schedule: SubscriptionSchedule())
    let source = Data(#"{"remarks":"Cedar","dns":{"servers":["https://dns.invalid"]},"outbounds":[{"protocol":"vless"}]}"#.utf8)
    for name in ["Delta", "Ember"] {
        _ = try await store.refresh(source, name: name, metadata: metadata, at: Date())
    }
    let local = try LocalXraySource(origin: .text, bytes: source, inspect: LocalXrayCatalog.inspect)
    _ = try await store.save(name: "Atlas", source: local)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("The profile list must not call Core")
        throw DaemonError.unavailable
    }), launch: { Issue.record("The profile list must not launch Core") })
    let vpn = TunnelFixture()
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: ["en"], connection: connection, vpn: vpn, xrayStore: store)
    try #require(!connection.usesPacketTunnel)
    await model.load()
    #expect(model.libraryState == (profileCount < 0 ? .failed : .ready))
    let frame = NSRect(x: 0, y: 0, width: 640, height: 600)
    let host = NSHostingView(rootView: ProfilesView(model: model, add: {}, edit: { _ in }, remove: {},
                                                  subscriptionRevision: UUID(), openSubscription: { _ in },
                                                  editLocalXray: { _ in })
        .frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    repeat {
        host.layoutSubtreeIfNeeded()
        if let table = profileTable(in: host), table.numberOfRows == max(0, profileCount) + 3 {
            #expect(!window.isVisible)
            #expect(table.selectedRow == -1)
            #expect(vpn.calls.isEmpty)
            return
        }
        try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    Issue.record("The native Profiles table never materialized all subscription and local source rows")
}
