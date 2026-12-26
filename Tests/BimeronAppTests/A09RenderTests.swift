import AppKit
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [137, 138, 139, 140, 141, 143, 144, 148, 149, 150, 152, 153, 154], ["en", "ru"])
@MainActor func renderA09LightFixture(number: Int, language: String) throws {
    let primaryLanguage = number == 138 ? "ru" : "en"
    guard language == primaryLanguage || ProcessInfo.processInfo.environment["BIMERON_A09_RENDER_DIR"] != nil else { return }
    let suffix = language == primaryLanguage ? "" : "-\(language)"
    let filename = "a09-light-\(number)\(suffix).png"
    let source = try ConfigDocument("""
        [Interface]
        Mode = vpn
        Name = Bimeron
        MTU = 1420
        IPv6 = enable
        """)
    let wg = [141, 144].contains(number)
    var draft = NetworkDraft(source, wireGuardFields: wg ? [:] : nil)
    switch number {
    case 139: draft.ipv6 = "disable"
    case 140, 148: draft.addresses = ["999"]
    case 149: draft.addresses = ["1.1.1.1", "2.2.2.2", "3.3.3.3", "4.4.4.4", "5.5.5.5"]
    case 150: draft.encrypted = true
    case 152:
        draft.encrypted = true
        draft.servers = [NetworkDraft.Server.presets[0].1]
    case 153:
        draft.encrypted = true
        draft.servers = [NetworkDraft.Server.presets[0].1,
                         .init(url: "https://dns.example/dns-query", bootstrap: "8.8.8.8")]
    case 154:
        draft.encrypted = true
        draft.servers = [.init(url: "invalid", bootstrap: "999")]
    default: break
    }

    let translate: (String) -> String = { Localization.text($0, language: language) }
    let height: CGFloat = switch number {
    case 137...141: 420
    case 143, 144, 148: 360
    case 150, 152: 460
    case 153: 600
    default: 560
    }
    let size = NSSize(width: number <= 141 ? 540 : 460, height: height)
    let view = Group {
        if number <= 141 {
            NetworkSettingsForm(draft: .constant(draft), translate: translate)
        } else {
            NetworkDNSForm(draft: .constant(draft), translate: translate, dismiss: { _ in })
        }
    }
    try renderA09(view.environment(\.locale, Locale(identifier: language)), size: size, filename: filename)
}

@Test @MainActor func renderA09ConfirmedInterfaceFixture() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let doc = try ConfigDocument.new(name: "Bimeron", key: "ss://aes-256-gcm:fixture@example.invalid:8388")
    let profile = StoredProfile(document: doc)
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let snapshot = NetworkInterfaceSnapshot(owner: owner, name: "utun7")
    let editor = EditorView(model: model, profile: profile, initialTab: .network,
                            interfaceObservation: { (snapshot, .init(libraryID: profile.id, identity: owner)) })
    #expect(editor.actualNetworkInterface == "utun7")
    try renderA09(editor, size: NSSize(width: 720, height: 600),
                  filename: "a09-light-137-confirmed-interface.png")
}

@MainActor private func renderA09<Content: View>(_ view: Content, size: NSSize, filename: String) throws {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
        .background(.white).environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= Int(size.width))
    #expect(bitmap.pixelsHigh >= Int(size.height))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let path = ProcessInfo.processInfo.environment["BIMERON_A09_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try png.write(to: directory.appending(path: filename), options: .atomic)
    }
}

@Test @MainActor func dnsActionsWriteThroughMutableDraftBinding() throws {
    let source = try ConfigDocument("[Interface]\nDNS = 1.1.1.1, 8.8.8.8\n")
    var draft = NetworkDraft(source)
    let rows = Binding(get: { draft.addresses }, set: { draft.addresses = $0 })

    let newRow = try #require(NetworkDNSForm.appendRow("", to: rows))
    #expect(newRow == 2)
    #expect(draft.addresses == ["1.1.1.1", "8.8.8.8", ""])
    #expect(draft.dnsError == .dns(newRow))
    rows[newRow].wrappedValue = "9.9.9.9"

    NetworkDNSForm.moveRow(in: rows, from: newRow, to: newRow - 1)
    #expect(draft.addresses == ["1.1.1.1", "9.9.9.9", "8.8.8.8"])
    NetworkDNSForm.moveRow(in: rows, from: 0, to: -1)
    #expect(draft.addresses == ["1.1.1.1", "9.9.9.9", "8.8.8.8"])

    let lastRow = try #require(NetworkDNSForm.appendRow("", to: rows))
    rows[lastRow].wrappedValue = "1.0.0.1"
    #expect(NetworkDNSForm.appendRow("", to: rows) == nil)
    #expect(try draft.documents().profile.value("Interface", "DNS") == "1.1.1.1, 9.9.9.9, 8.8.8.8, 1.0.0.1")
}
