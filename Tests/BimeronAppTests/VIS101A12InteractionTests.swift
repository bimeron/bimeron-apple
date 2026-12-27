import AppKit
import BimeronCoreCLI
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func settingsThemeMenuPersistsAndFollowsSystem(language: String) async throws {
    let settings = try IsolatedAppSettings()
    var applied: [AppTheme] = []
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language], applyTheme: { applied.append($0) })
    #expect(applied == [.system])
    #expect(model.theme == .system && model.theme.appearance == nil)
    try await withVIS101A12Host(SettingsView(model: model, quit: {}), height: 632) { host in
        let titles = language == "ru" ? ["Системная", "Светлая", "Тёмная"] : ["System", "Light", "Dark"]
        let menu = try await vis101Menu(host, item: titles[2], selected: titles[0])
        #expect(menu.items.map(\.title).filter { titles.contains($0) } == titles)
        let choices: [(Int, AppTheme, NSAppearance.Name?)] = [(2, .dark, .darkAqua), (1, .light, .aqua), (0, .system, nil)]
        for (index, theme, name) in choices {
            try vis101Choose(titles[index], in: try await vis101Menu(host, item: titles[index]))
            try await vis101Wait(host) { model.theme == theme }
            #expect(applied.last == theme)
            #expect(model.theme.appearance?.name == name)
            var restored: AppTheme?
            let reopened = try isolatedActionModel(settings: settings, applyTheme: { restored = $0 })
            #expect(reopened.theme == theme && restored == theme)
        }
    }
    settings.defaults.set("unsupported", forKey: "theme")
    let fallback = try isolatedActionModel(settings: settings)
    #expect(fallback.theme == .system)
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101SettingsUsesActualProfileMenu(language: String) async throws {
    let output = vis101A12Output
    let defaults = try IsolatedAppSettings()
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Unexpected Core request")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Unexpected Core launch") })
    let model = AppModel(library: ProfileLibrary(directory: directory), coreCLI: nil,
                         defaults: defaults.defaults, preferredLanguages: [language], connection: connection)
    _ = try await model.library.add(ConfigDocument.new(name: "Atlas", key: "socks5://127.0.0.1:1080"))
    let beacon = try await model.library.add(ConfigDocument.new(name: "Beacon", key: "socks5://127.0.0.1:1081"))
    await model.load()
    model.page = .settings
    let view = SettingsView(model: model, quit: { Issue.record("Unexpected Quit") })
    try await withVIS101A12Host(view, height: 632) { host in
        let languageTitles = ["English", "Russian"].map { Localization.text($0, language: language) }
        let proposedLanguage = language == "en" ? "ru" : "en"
        let languageMenu = try await vis101Menu(host, item: languageTitles[0])
        #expect(languageMenu.items.map(\.title).filter { languageTitles.contains($0) } == languageTitles)
        try vis101Choose(languageTitles[language == "en" ? 1 : 0], in: languageMenu)
        let proposal = model.pendingLanguage
        model.resolveLanguageChange(apply: false)
        #expect(proposal == proposedLanguage)
        #expect(model.language == language && model.pendingLanguage == nil)
        let menu = try await vis101Menu(host, item: "Beacon")
        #expect(menu.item(withTitle: "Atlas") != nil)
        try vis101Choose("Beacon", in: menu)
        try await vis101Wait(host) { model.launchPreferences.profileID == beacon.id }
        #expect(!model.launchPreferences.autoConnect && model.vpnCommand == nil)
        try vis101Capture(host, output: output, name: "vis101-197-\(language)-profile-selected")
    }
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101AWGScrollsRealVersionForm(language: String) async throws {
    let output = vis101A12Output
    let view = try await vis101WireGuard(language: language, version: "3.1")
    try await withVIS101A12Host(view, height: 600) { host in
        for (number, fraction) in [(134, CGFloat(0.55)), (133, CGFloat(1))] {
            try await vis101Scroll(host, fraction: fraction)
            try vis101Capture(host, output: output, name: "vis101-\(number)-\(language)-version-scroll")
        }
    }
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101WireGuardPreparedForms(language: String) async throws {
    let output = vis101A12Output
    for (number, position) in [(125, CGFloat(0.92)), (127, CGFloat(1))] {
        let view = try await vis101WireGuard(language: language, version: "", missingAddress: true)
        try await withVIS101A12Host(view, height: 740) { host in
            try await vis101Scroll(host, fraction: position)
            try vis101Capture(host, output: output, name: "vis101-\(number)-\(language)-prepared")
        }
    }

    let view = try await vis101WireGuard(language: language, version: "", error: WireGuardEditor.keyGenerationFailure)
    try await withVIS101A12Host(view, height: 600) { host in
        host.layoutSubtreeIfNeeded()
        try vis101Capture(host, output: output, name: "vis101-128-\(language)-prepared")
    }
}

@MainActor private func vis101Scroll(_ host: NSView, fraction: CGFloat) async throws {
    func find(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let document = scroll.documentView,
           document.bounds.height > scroll.contentView.bounds.height { return scroll }
        return view.subviews.lazy.compactMap(find).first
    }
    try await vis101Wait(host) { find(host) != nil }
    let scroll = try #require(find(host))
    let document = try #require(scroll.documentView)
    let limit = document.bounds.height - scroll.contentView.bounds.height
    let y = limit * (document.isFlipped ? fraction : 1 - fraction)
    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await vis101Wait(host) { abs(scroll.contentView.bounds.origin.y - y) < 2 }
}

private var vis101A12Output: URL? {
    ProcessInfo.processInfo.environment["BIMERON_VIS101_A12_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
}

@MainActor private func vis101WireGuard(language: String, version: String, error: String = "",
                                      missingAddress: Bool = false) async throws -> WireGuardEditor {
    let capabilities = Data(#"{"version":1,"capabilities":{"supported":true,"document_api":1,"reserved":true,"protocols":["wireguard","amneziawg"],"awg_versions":["1.0","1.5","2.0","3.1"],"key_operations":["generate_keypair"]}}"#.utf8)
    let address = missingAddress || !error.isEmpty ? "" : "192.0.2.2/32"
    let allowedIPs = missingAddress ? "0.0.0.0/0, ::/0" : ""
    let problems = missingAddress ? #"[{"code":"value_required","section":"Interface","field":"Address"}]"# : "[]"
    let inspection = Data(#"{"version":1,"format":"wireguard","awg_version":"\#(version)","fields":{"Interface/Address":"\#(address)","Peer/AllowedIPs":"\#(allowedIPs)"},"problems":\#(problems),"allowed_ips":{"ipv4":"none","ipv6":"none","coverage":"none"}}"#.utf8)
    let cli = try await WireGuardCLI { request in
        let object = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        switch object["op"] as? String {
        case "capabilities": return capabilities
        case "inspect": return inspection
        default:
            Issue.record("Unexpected WireGuard operation")
            throw WGFailure.invalidResponse
        }
    }
    let document = try await cli.inspect("[Interface]\nAddress = 192.0.2.2/32\n")
    return WireGuardEditor(document: document, cli: cli, backend: cli.capabilities,
                           translate: { Localization.text($0, language: language) }, initialError: error) { _ in
        Issue.record("A fixture must not save a document")
    }
}

@MainActor private func withVIS101A12Host<Content: View>(_ content: Content, height: CGFloat,
                                                       _ body: (NSView) async throws -> Void) async throws {
    let frame = NSRect(x: 0, y: 0, width: 800, height: height)
    let host = NSHostingView(rootView: content.frame(width: 800, height: height)
        .background(AppPalette.canvas(.light)).environment(\.colorScheme, .light))
    host.frame = frame
    host.appearance = NSAppearance(named: .aqua)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await body(host)
    #expect(!window.isVisible && !window.isKeyWindow)
}

@MainActor private func vis101Wait(_ host: NSView, until ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    repeat {
        host.layoutSubtreeIfNeeded()
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    } while ContinuousClock.now < deadline
    try #require(ready(), "The real UI control or its updated state did not appear")
}

@MainActor private func vis101Menu(_ root: NSView, item: String, selected: String? = nil) async throws -> NSMenu {
    func find(_ view: NSView) -> NSMenu? {
        if let popup = view as? NSPopUpButton, let menu = popup.menu, menu.item(withTitle: item) != nil,
           selected == nil || popup.titleOfSelectedItem == selected { return menu }
        return view.subviews.lazy.compactMap(find).first
    }
    try await vis101Wait(root) { find(root) != nil }
    return try #require(find(root))
}

@MainActor private func vis101Choose(_ title: String, in menu: NSMenu) throws {
    let item = try #require(menu.item(withTitle: title))
    try #require(item.isEnabled)
    menu.performActionForItem(at: menu.index(of: item))
}

@MainActor private func vis101Capture(_ host: NSView, output: URL?, name: String) throws {
    guard let output else { return }
    host.displayIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    try png.write(to: output.appending(path: name + ".png"), options: .atomic)
}
