import AppKit
import BimeronCoreCLI
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

enum LocalizedRenderSize: String, CaseIterable {
    case compact = "720x600"
    case standard = "855x632"
    case expanded = "1050x760"

    var size: NSSize {
        switch self {
        case .compact: NSSize(width: 720, height: 600)
        case .standard: NSSize(width: 855, height: 632)
        case .expanded: NSSize(width: 1050, height: 760)
        }
    }
}

@Test(arguments: ["en", "ru"], LocalizedRenderSize.allCases)
@MainActor func renderSeven39Settings(language: String, viewport: LocalizedRenderSize) async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language],
                                       applyLoginRegistration: { _ in
        Issue.record("Rendering must not change login registration")
        return .disabled
    }, authorizeNotifications: {
        Issue.record("Rendering must not request authorization")
        return false
    })
    model.page = .settings
    model.launchCoordinator.services.readLogin { .requiresApproval }
    await model.launchCoordinator.services.readNotifications(true) { false }
    #expect(model.language == language)
    #expect(model.launchCoordinator.services.notificationsDenied)
    let view = MainWindow(model: model, quit: { Issue.record("Rendering must not quit") })
    try saveSeven39Render(view, surface: "settings", language: language, viewport: viewport)
}

@Test(arguments: ["en", "ru"], LocalizedRenderSize.allCases)
@MainActor func renderSeven39WireGuard(language: String, viewport: LocalizedRenderSize) async throws {
    let capabilities = Data(#"{"version":1,"capabilities":{"supported":true,"document_api":1,"reserved":true,"protocols":["wireguard","amneziawg"],"awg_versions":["1.0","1.5","2.0","3.1"],"key_operations":[]}}"#.utf8)
    let inspection = Data(#"{"version":1,"format":"wireguard","awg_version":"","fields":{"Interface/Address":"192.0.2.2/32","Peer/Endpoint":"192.0.2.1:51820","Peer/Reserved":"1,2,3","Peer/AllowedIPs":"invalid"},"problems":[{"section":"Peer","field":"AllowedIPs","code":"wireguard_allowed_ips_invalid"}],"allowed_ips":{"ipv4":"none","ipv6":"none","coverage":"none"}}"#.utf8)
    let cli = try await WireGuardCLI { request in
        let object = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        switch object["op"] as? String {
        case "capabilities": return capabilities
        case "inspect": return inspection
        default:
            Issue.record("Rendering must not issue an edit or key operation")
            throw WGFailure.invalidResponse
        }
    }
    let document = try await cli.inspect("[Interface]\nAddress = 192.0.2.2/32\n[Peer]\nAllowedIPs = invalid\n")
    let view = WireGuardEditor(document: document, cli: cli, backend: cli.capabilities,
                              translate: { Localization.text($0, language: language) }) { _ in
        Issue.record("Rendering must not publish the document")
    }
    .padding(16)
    try saveSeven39Render(view, surface: "wireguard", language: language, viewport: viewport)
}

@MainActor private func saveSeven39Render<Content: View>(_ view: Content, surface: String, language: String,
                                                       viewport: LocalizedRenderSize) throws {
    let size = viewport.size
    let content = view.frame(width: size.width, height: size.height)
        .background(.white)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: language))
    let host = NSHostingView(rootView: content)
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= Int(size.width) && bitmap.pixelsHigh >= Int(size.height))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_SEVEN39_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appending(path: "\(surface)-\(language)-\(viewport.rawValue).png"), options: .atomic)
    }
}
