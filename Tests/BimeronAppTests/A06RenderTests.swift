import AppKit
import BimeronModel
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["import", "error", "edit", "clone-editor", "no-usable", "group"], ["en", "ru"])
@MainActor func renderA06LightFixture(surface: String, language: String) async throws {
    guard language == "en" || ProcessInfo.processInfo.environment["BIMERON_A06_RENDER_DIR"] != nil else { return }
    let translate: (String) -> String = { Localization.text($0, language: language) }
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let cedar = #"{"remarks":"Cedar","dns":{"servers":["https://example.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let delta = cedar.replacingOccurrences(of: "Cedar", with: "Delta")
    let group = "[\n\(cedar),\n\(delta)\n]"
    let view: LocalXrayView
    switch surface {
    case "import":
        view = LocalXrayView(store: store, translate: translate, onSave: { _ in Issue.record("Unexpected save") })
    case "error":
        let issue = LocalXrayView.inspectionMessage(.syntax(line: 1, column: 1), translate: translate)
        if language == "ru" { #expect(issue == "Ошибка JSON в строке 1, столбце 1.") }
        view = LocalXrayView(rendering: store, name: "Demo", text: "invalid",
                             issue: issue, translate: translate)
    case "edit", "clone-editor":
        let name = surface == "edit" ? "Editable" : "Remote"
        let text = surface == "edit" ? cedar : group
        let source = try LocalXraySource(origin: .text, bytes: Data(text.utf8),
                                         inspect: LocalXrayCatalog.inspect)
        let saved = try await store.save(name: name, source: source)
        let existing = try await store.load(saved.id, inspect: LocalXrayCatalog.inspect)
        if surface == "clone-editor" {
            view = LocalXrayView(store: store, cloning: existing.source, name: existing.name, translate: translate, onSave: { _ in Issue.record("Unexpected save") })
            #expect(view.title == LocalizedStringKey(translate("Clone Xray JSON")))
            #expect(view.existing == nil)
        } else {
            view = LocalXrayView(rendering: store, existing: existing, name: existing.name,
                                 text: String(decoding: existing.source.bytes, as: UTF8.self), translate: translate)
            #expect(view.title == LocalizedStringKey(translate("Edit Xray JSON")))
        }
        #expect(!view.allowsNewSourceControls)
    case "no-usable":
        let unsupported = cedar.replacingOccurrences(of: "freedom", with: "unsupported")
        let preview = try LocalXraySource(origin: .text, bytes: Data(unsupported.utf8),
                                          inspect: LocalXrayCatalog.inspect)
        view = LocalXrayView(rendering: store, name: "Cedar", preview: preview, translate: translate)
    default:
        let preview = try LocalXraySource(origin: .text, bytes: Data(group.utf8),
                                          inspect: LocalXrayCatalog.inspect)
        view = LocalXrayView(rendering: store, name: "Atlas", preview: preview, picking: true, translate: translate)
    }

    let size = NSSize(width: 622, height: 500)
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: language)).background(.white))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A06_RENDER_DIR"] {
        let target = URL(fileURLWithPath: output, isDirectory: true)
            .appending(path: "a06-light-\(surface)\(language == "en" ? "" : "-ru").png")
        try png.write(to: target, options: .atomic)
    }
}
