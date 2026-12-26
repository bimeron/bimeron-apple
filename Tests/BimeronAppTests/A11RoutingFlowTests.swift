import AppKit
import BimeronGeoData
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@MainActor
@Test func saveAndReopenGeoRoutingDraft() throws {
    var document = try ConfigDocument.new(name: "Fixture", key: "socks5://localhost:1080")
    let prior = RoutingRule(id: 0, type: "GeoSite", destination: "openai")
    let add = RoutingRowDraft(original: document, rule: prior, isNew: true)
    try #require(add.apply(prior, to: &document))

    let edit = RoutingRowDraft(original: document, rule: try #require(document.rules.first))
    var changed = edit.rule
    changed.type = "GeoIP"
    changed.destination = try RoutingRule(id: changed.id, type: changed.type,
                                          destination: "ca, de").validatedDestination()

    var unrelatedEdit = document
    unrelatedEdit.set("Routing", "Default", "direct")
    #expect(!edit.apply(changed, to: &unrelatedEdit))
    #expect(unrelatedEdit.rules.first?.type == "GeoSite")

    try #require(edit.apply(changed, to: &document))
    let reopened = RoutingRowDraft(original: document, rule: try #require(document.rules.first))
    #expect(document.rules.count == 1)
    #expect(reopened.rule.type == "GeoIP")
    #expect(reopened.rule.destination == "ca, de")

    if let output = ProcessInfo.processInfo.environment["BIMERON_A11_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let editor = RoutingRowEditor(draft: reopened, wireGuard: false, catalog: GeoSuggestedCatalog.groups(for:),
                                      installed: { _ in ["ca", "de"] }, t: { $0 },
                                      save: { _ in Issue.record("Rendering saved a rule") })
        let host = NSHostingView(rootView: editor.frame(width: 610, height: 510)
            .background(.white).environment(\.colorScheme, .light))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 610, height: 510)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("a11-light-158-reopened.png"), options: .atomic)
    }
}
