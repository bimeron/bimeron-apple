import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func renderA04LightFixtures(language: String) async throws {
    guard language == "en" || ProcessInfo.processInfo.environment["BIMERON_A04_RENDER_DIR"] != nil else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let library = ProfileLibrary(directory: root.appending(path: "profiles"))
    let model = AppModel(library: library, coreCLI: nil,
                         defaults: settings.defaults, preferredLanguages: [language], connection: connection)
    #expect(model.language == language)
    let output = ProcessInfo.processInfo.environment["BIMERON_A04_RENDER_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
    if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

    func render(_ id: String, _ document: ConfigDocument, _ tab: EditorTab,
                drafts: ProtocolDrafts? = nil, height: CGFloat = 600, colorScheme: ColorScheme = .light) throws {
        let view = EditorView(model: model, profile: StoredProfile(document: document),
                              creating: drafts != nil, initialTab: tab, initialDrafts: drafts)
            .frame(width: 800, height: height)
            .environment(\.colorScheme, colorScheme)
            .environment(\.locale, Locale(identifier: language))
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 800, height: height)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        if let output {
            try png.write(to: output.appending(path: "a04-\(id)\(language == "en" ? "" : "-ru").png"), options: .atomic)
        }
    }

    var local = try ConfigDocument.new(name: "Beacon", key: "ss://aes-256-gcm:fixture@192.0.2.1:443")
    local.setMode("proxy")
    try render("dark-proxy-general", local, .general, colorScheme: .dark)
    let initial = try EditorProtocol.ss.document(name: "Atlas", values: [:])
    let variants: [(EditorProtocol, String)] = [
        (.ss, "ss"), (.socks5, "socks5"), (.vless, "vless"), (.ssh, "ssh"), (.trojan, "trojan"),
        (.http, "http"), (.https, "https"), (.naiveH2, "naive-h2"), (.masque, "masque"),
        (.hysteria2, "hysteria2"), (.vmess, "vmess"), (.tuic, "tuic"), (.anytls, "anytls"),
        (.naiveQUIC, "naive-quic")
    ]
    for (variant, id) in variants {
        var drafts = ProtocolDrafts(creationDocument: initial)
        let document = try drafts.select(variant, current: initial)
        try render("light-\(id)", document, .general, drafts: drafts)
        if variant != .socks5 { try render("light-\(id)-protocol", document, .upstream, drafts: drafts) }
    }

    var ss = initial
    for plugin in ["obfs-local", "v2ray-plugin"] {
        ss.set("AccessKey", "Plugin", plugin)
        try render("light-plugin-\(plugin)", ss, .general, drafts: ProtocolDrafts(creationDocument: initial))
    }
    for transport in ["tcp", "ws", "grpc", "xhttp"] {
        for security in ["tls", "reality"] {
            let document = try EditorProtocol.vless.document(name: "Atlas", values: [
                "Network": transport, "Security": security
            ])
            let fullHeight = transport == "tcp" || (security == "reality" && ["grpc", "xhttp"].contains(transport))
            try render("light-vless-\(transport)-\(security)", document, .upstream, height: fullHeight ? 1050 : 600)
        }
        if transport != "xhttp" {
            let document = try EditorProtocol.trojan.document(name: "Atlas", values: ["Network": transport])
            try render("light-trojan-\(transport)", document, .upstream)
        }
    }

    var retainedShadow = try EditorProtocol.vless.document(name: "Atlas", values: [
        "Network": "tcp", "Security": "reality"
    ])
    retainedShadow.setShadowTLSEnabled(true)
    retainedShadow.setShadowTLSValue("ServerName", "fixture.example.invalid")
    retainedShadow.setShadowTLSValue("Password", "fixture-only")
    retainedShadow.set("AccessKey", "Network", "ws")
    try render("light-vless-ws-reality-retained-shadowtls", retainedShadow, .upstream, height: 1050)

    var shadow = initial
    shadow.setShadowTLSEnabled(true)
    try render("light-shadowtls", shadow, .upstream)
    for (id, uri) in [
        ("edit-profile", "ss://aes-256-gcm:fixture@example.invalid:8388"),
        ("fixture-socks", "socks5://example.invalid:1080"),
        ("fixture-vless", "vless://123e4567-e89b-12d3-a456-426614174000@example.invalid:443?security=tls"),
        ("fixture-hy2", "hy2://fixture@example.invalid:443")
    ] {
        let document = try ConfigDocument.new(name: "Atlas", key: uri)
        try render(id, document, .general)
    }
    try render("fixture-key", ConfigDocument("[Profile]\nVersion = 1\nName = Fixture\n[AccessKey]\nKey = socks5://example.invalid:1080\n"), .general)
    try render("light-raw", initial, .raw)
    try render("light-raw-error", ConfigDocument("invalid"), .raw)
    try await renderA04RemainingFixtures(library: library, root: root, render: {
        try render($0, $1, $2, drafts: $3)
    })
    #expect(model.vpnCommand == nil)
}

@Test @MainActor func acceptingRawSOCKS5SelectsVisibleGeneralTab() throws {
    let previous = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    let raw = try EditorProtocol.socks5.document(name: "Fixture", values: ["Server": "proxy.example.invalid"])
    var drafts = ProtocolDrafts(creationDocument: previous)
    #expect(EditorView.visibleTab(.upstream, creating: true, protocolChoice: drafts.selected) == .upstream)
    try drafts.acceptRaw(raw, previous: previous)
    #expect(drafts.selected == .socks5)
    #expect(EditorView.visibleTab(.upstream, creating: true, protocolChoice: drafts.selected) == .general)
    #expect(EditorView.visibleTab(.network, creating: true, protocolChoice: drafts.selected) == .network)
    #expect(EditorView.visibleTab(.upstream, creating: false, protocolChoice: drafts.selected) == .upstream)
}
