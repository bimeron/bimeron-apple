import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["disconnected", "connected", "connecting", "stopping", "reconnecting", "connected-backoff", "failed"])
@MainActor func renderA02MenuStatesWithoutWindow(state: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: directory)
    for name in ["Atlas", "Beacon"] {
        _ = try await library.add(ConfigDocument.new(name: name, key: "socks5://localhost:1080"))
    }

    let active = state != "disconnected"
    let connection = CoreConnection(client: DaemonClient(exchange: { request in
        #expect(["hello", "events"].contains(request.command))
        let payload: [String: Any] = [
            "version": 1, "id": request.id, "instance": "fixture",
            "daemon_session_guards": true,
            "status": ["State": state == "connected-backoff" ? "connected" : state, "Session": ["id": "vpn", "active": active]]
        ]
        return try DaemonProtocol.decode(JSONSerialization.data(withJSONObject: payload) + Data([10]),
                                         request: request)
    }), launch: { Issue.record("Rendering must not launch Core") })
    let vpn = TunnelFixture()
    vpn.active = active
    vpn.stopAllowed = state != "stopping"
    vpn.state = switch state {
    case "connected", "connected-backoff": .connected
    case "connecting": .connecting
    case "reconnecting": .reconnecting
    case "stopping": .stopping
    case "failed": .failed
    default: .stopped
    }
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: ["ru"], connection: connection, vpn: vpn)
    await model.load()
    if active {
        vpn.activeProfileID = model.profiles.last?.id
        if let id = vpn.activeProfileID, let identity = vpn.identity {
            vpn.profileOwnership = .init(libraryID: id, identity: identity)
        }
    }
    try #require(!connection.usesPacketTunnel)
    await connection.refresh()
    if state == "reconnecting" || state == "connected-backoff" {
        let reply = """
        {"version":1,"result":{"instance":"fixture","session":"vpn","attempt":1,"event_drops":0,"snapshot":{
        "status":{"State":"reconnecting","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"},
        "ReconnectPhase":"waiting","ReconnectAttempt":2,"NextAttemptAt":"1970-01-01T00:01:00Z"}}}}
        """
        let snapshot = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(reply.utf8))
        let recovery = try #require(snapshot.acceptedResult?.recovery)
        model.launchCoordinator.recovery.bind(recovery.identity)
        model.launchCoordinator.recovery.update(recovery, now: Date(timeIntervalSince1970: 30))
    }

    let expected: String = switch state {
    case "connected": "Core: connected"
    case "connecting": "Core: connecting"
    case "failed": "Core: connection failed"
    case "stopping": "Core: stopping; cleanup pending"
    case "reconnecting", "connected-backoff": "Core: reconnecting"
    default: "Not connected"
    }
    #expect(model.menuBarStatusLabel == model.t(expected))
    #expect(model.menuBarTooltip == "Bimeron — " + model.t(expected))
    if state == "stopping" {
        #expect(model.action(for: model.activeID) == nil)
    }
    #expect(model.retryTarget == nil)
    #expect(model.vpnCommand == nil)

    let expectedBadge: MenuBarStatusIcon.Badge = switch state {
    case "connected": .connected
    case "failed": .failed
    default: .none
    }
    #expect(model.menuBarBadge == expectedBadge)

    let content = VStack(alignment: .leading) {
        MenuBarContent(model: model)
    }
    .padding()
    .frame(width: 350, height: 360, alignment: .topLeading)
    .environment(\.colorScheme, .light)
    .background(.white)
    let host = NSHostingView(rootView: content)
    host.frame = NSRect(x: 0, y: 0, width: 350, height: 360)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A02_RENDER_DIR"] {
        try png.write(to: URL(fileURLWithPath: output, isDirectory: true)
            .appending(path: "a02-menu-state-\(state).png"), options: .atomic)
    }

    if state == "connected" {
        let currentID = try #require(model.menuCurrentProfileID)
        model.performVPNAction(for: currentID)
        #expect(model.menuBarBadge == .none)
        await model.vpnCommand?.value
        #expect(vpn.calls == ["manual"])
    }
}

@Test @MainActor func menuBarStatusIconRendersDistinctTemplateMarks() throws {
    let states: [(String, MenuBarStatusIcon.Badge)] = [("plain", .none), ("connected", .connected), ("failed", .failed)]
    var bitmaps: Set<Data> = []
    for (name, badge) in states {
        let icon = MenuBarStatusIcon.image(for: badge)
        #expect(icon.isTemplate)
        #expect(icon.size == CGSize(width: badge == .failed ? 28 : 18, height: 18))
        let tiff = try #require(icon.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        if badge == .connected {
            var hasOpaqueWhitePixel = false
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0 else { continue }
                    #expect(color.redComponent == 1 && color.greenComponent == 1 && color.blueComponent == 1)
                    hasOpaqueWhitePixel = hasOpaqueWhitePixel || color.alphaComponent == 1
                }
            }
            #expect(hasOpaqueWhitePixel)
        }
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmaps.insert(png).inserted)
        if let output = ProcessInfo.processInfo.environment["BIMERON_A02_RENDER_DIR"] {
            try png.write(to: URL(fileURLWithPath: output, isDirectory: true)
                .appending(path: "a02-menu-icon-\(name).png"), options: .atomic)
        }
    }
}
