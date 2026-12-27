import AppKit
import BimeronGeoData
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

#if DEBUG
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BIMERON_A11_RENDER_DIR"] != nil))
@MainActor
struct A11RenderTests {
    @Test(arguments: [158, 159, 173, 174, 175, 176, 177, 178, 179, 180, 181, 182, 183, 184], ["en", "ru"])
    func routingAndGroups(_ number: Int, language: String) throws {
        let translate: (String) -> String = { Localization.text($0, language: language) }
        let kind: GeoDataKind = [158, 173, 174, 175].contains(number) ? .geoip : .geosite
        let catalog = GeoSuggestedCatalog.groups(for: kind) + extraGroups(for: number)
        let installed = Set(catalog.map(\.id))
        if number == 158 || number == 159 {
            let rule = RoutingRule(id: 0, type: kind == .geoip ? "GeoIP" : "GeoSite",
                                   destination: kind == .geoip ? "ca" : "openai")
            let document = try ConfigDocument.new(name: "Fixture", key: "socks5://localhost:1080")
            let draft = RoutingRowDraft(original: document, rule: rule, isNew: true)
            try save(RoutingRowEditor(draft: draft, wireGuard: false, catalog: { _ in catalog },
                                      installed: { _ in installed }, t: translate,
                                      save: { _ in Issue.record("Render saved a rule") }),
                     number: number, width: 610, height: 510, language: language)
            return
        }
        let query = switch number {
        case 174, 175: "canada"
        case 180: "google"
        case 181, 184: "zzzzzzzz"
        default: ""
        }
        let topic = switch number {
        case 177, 178, 181: Optional("AI tools")
        case 179: Optional("Other")
        default: Optional<String>.none
        }
        let selected: Set<String> = switch number {
        case 175: ["ca"]
        case 176, 177, 178, 181: ["openai"]
        case 182, 184: ["openai", "legacy"]
        default: []
        }
        let selection = GeoSelection(kind: kind, selected: selected)
        try save(GeoGroupEditor(selection: .constant(selection), catalog: catalog, installed: installed,
                                topic: topic, search: query, selectedOnly: (182...184).contains(number),
                                topicsExpanded: number != 178, t: translate),
                 number: number, width: kind == .geoip ? 451 : 765, height: 450, language: language)
    }

    private func extraGroups(for number: Int) -> [GeoGroup] {
        switch number {
        case 173:
            [("fr", "France"), ("jp", "Japan"), ("br", "Brazil"), ("au", "Australia"),
             ("fastly", "Fastly"), ("telegram", "Telegram"), ("tor", "Tor networks")]
                .map { GeoGroup(id: $0.0, name: $0.1, topic: "Countries and networks") }
        case 176, 179:
            [
                GeoGroup(id: "sample-education", name: "Sample education", topic: "Work and education"),
                GeoGroup(id: "sample-retail", name: "Sample retail", topic: "Shopping and services"),
                GeoGroup(id: "sample-monitoring", name: "Sample monitoring", topic: "Other"),
                GeoGroup(id: "sample-community", name: "Sample community", topic: "Other"),
                GeoGroup(id: "sample-entertainment", name: "Sample entertainment", topic: "Communication and entertainment")
            ]
        default:
            []
        }
    }

    @Test(arguments: Array(185...191), ["en", "ru"])
    func databases(_ number: Int, language: String) async throws {
        let fixture = try GeoDatabaseFixture()
        let manifest: GeoManifest?
        switch number {
        case 189, 190:
            manifest = nil
        case 191:
            let (release, file) = try #require(try await fixture.services.chooseFile(.geoip))
            manifest = try await fixture.store.update(geoip: .local(release, file), geosite: .disable).manifest
        default:
            manifest = try await fixture.importPair().manifest
        }
        try save(GeoDatabasesView(manifest: manifest, downloading: number == 190 ? .geoip : nil,
                                  perform: { _, _ in Issue.record("Render invoked a database action") },
                                  offerRestart: .constant(false), apply: { _ in Issue.record("Render restarted") },
                                  fixtureMode: true, translate: { Localization.text($0, language: language) }, initiallyExpanded: number == 186 ? [.geoip, .geosite] : number == 188 ? [.geosite] : [],
                                  initiallyOpenActions: number == 187 ? .geoip : number == 188 ? .geosite : nil),
                 number: number, width: 581, height: 430, language: language)
    }

    @Test
    func longSelectionPreview() throws {
        let catalog = (1...30).map { GeoGroup(id: "group-\($0)", name: "Group \($0)", topic: "Other") }
        let selected = Set(catalog.map(\.id))
        let picker = GeoGroupPicker(selection: .constant(GeoSelection(kind: .geosite, selected: selected)),
                                    catalog: catalog, installed: selected)
        try save(picker, number: 159, width: 451, height: 190, suffix: "-long-preview")
    }

    private func save<Content: View>(_ content: Content, number: Int, width: CGFloat, height: CGFloat, suffix: String = "", language: String = "en") throws {
        let output = try #require(ProcessInfo.processInfo.environment["BIMERON_A11_RENDER_DIR"])
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let host = NSHostingView(rootView: content.frame(width: width, height: height)
            .background(.white).environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: language)))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("a11-light-\(number)\(suffix)\(language == "en" ? "" : "-ru").png"), options: .atomic)
    }
}
#endif
