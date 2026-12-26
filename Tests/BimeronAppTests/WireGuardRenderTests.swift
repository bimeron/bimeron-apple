import AppKit
import BimeronCoreCLI
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["plain", "raw", "raw-key-invalid", "key-invalid", "allowed-empty", "allowed-invalid",
                  "reserved", "1.0", "1.5", "2.0", "3.1", "long-allowed"])
@MainActor
func renderWireGuardLightFixture(state: String) async throws {
    try await renderWireGuardFixture(state: state)
}

@Test(arguments: ["en", "ru"], [65, 117, 118, 119, 120, 121, 122, 124, 129, 130, 131, 132, 172])
@MainActor func renderSeven39WireGuardGallery(language: String, number: Int) async throws {
    guard ProcessInfo.processInfo.environment["BIMERON_SEVEN39_GALLERY_DIR"] != nil else { return }
    if number == 172 {
        let prefixes = (1...18).map { "192.0.2.\($0)/32" }
        let view = RoutingPrefixListView(prefixes: prefixes, t: { Localization.text($0, language: language) })
        try await saveWireGuardFixture(view, size: NSSize(width: 470, height: 620),
                                 state: "allowed-list", language: language, gallery: number, expectedRows: prefixes.count)
        return
    }
    let states = [65: "general", 117: "empty-raw", 118: "raw", 119: "bimeron-raw",
                  120: "plain", 121: "key-invalid", 122: "allowed-empty", 124: "reserved",
                  129: "1.0", 130: "1.5", 131: "2.0", 132: "3.1"]
    try await renderWireGuardFixture(state: try #require(states[number]), language: language, gallery: number)
}

@MainActor private func renderWireGuardFixture(state: String, language: String = "en", gallery: Int? = nil) async throws {
    let versions = ["1.0", "1.5", "2.0", "3.1"]
    let version = versions.contains(state) ? state : ""
    var fields = ["Interface/PrivateKey": "synthetic-private-key",
                  "Interface/Address": "192.0.2.2/32",
                  "Peer/PublicKey": "synthetic-server-key",
                  "Peer/Endpoint": "192.0.2.1:51820",
                  "Peer/AllowedIPs": "0.0.0.0/0, ::/0"]
    var problems: [[String: String]] = []
    switch state {
    case "empty-raw": fields = [:]
    case "key-invalid", "raw-key-invalid":
        fields["Interface/PrivateKey"] = "short"
        problems = [["section": "Interface", "field": "PrivateKey", "code": "wireguard_key_invalid"]]
    case "allowed-empty":
        fields.removeValue(forKey: "Peer/AllowedIPs")
        problems = [["section": "Peer", "field": "AllowedIPs", "code": "value_required"]]
    case "allowed-invalid":
        fields["Peer/AllowedIPs"] = "invalid"
        problems = [["section": "Peer", "field": "AllowedIPs", "code": "wireguard_allowed_ips_invalid"]]
    case "reserved":
        fields["Peer/Reserved"] = "7"
        problems = [["section": "Peer", "field": "Reserved", "code": "number_invalid"]]
    case "1.0": fields["Interface/Jc"] = "4"
    case "1.5": fields["Interface/I1"] = "<t>"
    case "2.0": fields["Interface/S3"] = "16"
    case "3.1":
        fields["Interface/RandomTrailers"] = "true"
        fields["Interface/DisableCookies"] = "false"
    case "long-allowed":
        fields["Peer/AllowedIPs"] = (1...18).map { "192.0.2.\($0)/32" }.joined(separator: ", ")
    default: break
    }
    var reply: [String: Any] = [
        "version": 1, "format": "wireguard", "awg_version": version, "fields": fields, "problems": problems,
        "allowed_ips": ["ipv4": "partial", "ipv6": "none", "coverage": "partial"]
    ]
    if ["raw", "raw-key-invalid", "empty-raw"].contains(state) { reply["fields_error"] = "Ambiguous source" }
    let inspection = try JSONSerialization.data(withJSONObject: reply)
    let capabilities = Data(#"{"version":1,"capabilities":{"supported":true,"document_api":1,"reserved":true,"protocols":["wireguard","amneziawg"],"awg_versions":["1.0","1.5","2.0","3.1"],"key_operations":["generate_keypair","public_key","generate_preshared_key"]}}"#.utf8)
    let cli = try await WireGuardCLI { request in
        let object = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
        switch object["op"] as? String {
        case "capabilities": return capabilities
        case "inspect": return inspection
        default:
            Issue.record("Rendering must not issue edit or key requests")
            throw WGFailure.invalidResponse
        }
    }
    let rawKey = state == "raw-key-invalid" ? "short" : "synthetic-private-key"
    let document = try await cli.inspect(state == "empty-raw" ? "" : "[Interface]\nPrivateKey = \(rawKey)\n\n[Peer]\nAllowedIPs = 0.0.0.0/0, ::/0\n")
    let height: CGFloat = switch version {
    case "1.0": 1360
    case "1.5": 1550
    case "2.0": 1620
    case "3.1": 2010
    default: 1000
    }
    if let gallery, [65, 119].contains(gallery) {
        let settings = try IsolatedAppSettings()
        let model = try isolatedActionModel(settings: settings, preferredLanguages: [language])
        let source = try ConfigDocument("[Profile]\nVersion = 1\n\n[AccessKey]\nFile = wireguard.conf\n\n[Interface]\nMode = vpn\nName = Fixture\n\n[Routing]\nDefault = proxy\n")
        let context = EditorView.WireGuardContext(document: document, cli: cli, backend: cli.capabilities,
                                                  save: { _, _ in Issue.record("Rendering must not save") })
        let view = EditorView(model: model, profile: StoredProfile(document: source),
                              creating: true, wireGuard: context, initialTab: gallery == 65 ? .general : .raw)
        try await saveWireGuardFixture(view, size: NSSize(width: 800, height: 600),
                                 state: state, language: language, gallery: gallery)
        return
    }
    let view = WireGuardEditor(document: document, cli: cli, backend: cli.capabilities,
                               translate: { Localization.text($0, language: language) }) { _ in
        Issue.record("Rendering must not publish the document")
    }.padding(16)
    try await saveWireGuardFixture(view, size: NSSize(width: 720, height: height),
                             state: state, language: language, gallery: gallery)
}

@MainActor private func saveWireGuardFixture<Content: View>(_ view: Content, size: NSSize, state: String,
                                                            language: String, gallery: Int?, expectedRows: Int? = nil) async throws {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
        .background(.white)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: language)))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    let window = expectedRows.map { _ in
        NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    }
    window?.appearance = NSAppearance(named: .aqua)
    window?.contentView = host
    defer { window?.contentView = nil }
    host.layoutSubtreeIfNeeded()
    if let expectedRows {
        func nativeTable(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { nativeTable(in: $0) }.first
        }
        func ready() -> Bool {
            guard let table = nativeTable(in: host), table.numberOfRows == expectedRows else { return false }
            return (0..<expectedRows).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false) != nil }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        try #require(ready(), "All AllowedIPs rows must be rendered before capture")
        #expect(window?.isVisible == false)
        host.displayIfNeeded()
    }
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(bitmap.pixelsWide >= Int(size.width))
    #expect(bitmap.pixelsHigh >= Int(size.height))
    let variable = gallery == nil ? "BIMERON_A08_RENDER_DIR" : "BIMERON_SEVEN39_GALLERY_DIR"
    if let output = ProcessInfo.processInfo.environment[variable] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        if gallery != nil { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let filename = gallery.map { "a12-\($0)-\(language)-\(state).png" } ?? "a08-light-\(state).png"
        try png.write(to: directory.appending(path: filename), options: .atomic)
    }
}
