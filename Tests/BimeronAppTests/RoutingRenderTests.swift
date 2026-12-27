import AppKit
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [155, 156, 157, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 170, 171], ["en", "ru"])
@MainActor func renderRoutingLightFixture(number: Int, language: String) async throws {
    guard language == "en" || ProcessInfo.processInfo.environment["BIMERON_A10_RENDER_DIR"] != nil else { return }
    let suffix = language == "en" ? "" : "-ru"
    let locale = Locale(identifier: language)
    let wireGuard = (160...169).contains(number)
    let hasRow = ![156, 160, 166, 167, 168, 169, 170, 171].contains(number)
    let action = "proxy"
    let fallback = number == 165 ? "direct" : "proxy"
    var source = "[Routing]\nDefault = \(fallback)\n"
    if hasRow {
        let condition: String
        switch number {
        case 161:
            condition = "CIDR = 192.0.2.1, 2001:db8::/32"
        case 163:
            // An imported matcher exposes the unavailable-type guidance in the native form.
            condition = "GeoSite = github"
        default:
            condition = "Domain = example.org"
        }
        source += "[Rule]\n\(condition)\nAction = \(action)\n"
    }
    if number == 167 { source += "AllowedIPsMode = block\n" }
    let longPrefixes = (1...18).map { "192.0.2.\($0)/32" }.joined(separator: ", ")
    let allowedIPs: String? = switch number {
    case 168: nil
    case 169: longPrefixes
    default: wireGuard ? "0.0.0.0/0, ::/0" : nil
    }
    if number == 170 {
        source += "[Rule]\nDomain = example.org\nCIDR = 192.0.2.0/24\nAction = block\n"
    }
    let document = try ConfigDocument(source)
    if number == 170 {
        try #require(document.formEditingIssue != nil)
        let settings = try IsolatedAppSettings()
        let model = try isolatedActionModel(settings: settings, preferredLanguages: [language])
        try await captureRoutingFixture(
            EditorView(model: model, profile: StoredProfile(document: document), initialTab: .routing),
            number: number, size: NSSize(width: 720, height: 560), suffix: "-raw-editor" + suffix, locale: locale
        )
    }
    let translation: (String) -> String = { Localization.text($0, language: language) }
    if number == 171 {
        try await captureRoutingFixture(RoutingLimitsView(wireGuard: false, t: translation),
                                  number: number, size: NSSize(width: 470, height: 245), suffix: suffix, locale: locale)
    } else if number == 169 {
        try await captureRoutingFixture(RoutingPrefixListView(prefixes: RoutingPeerPrefixes(longPrefixes).values, t: translation),
                                  number: number, size: NSSize(width: 470, height: 620), suffix: suffix, expectedRows: 18, locale: locale)
    } else if [157, 161, 162, 163, 164].contains(number) {
        let row = try #require(document.rules.first)
        var draft = RoutingRowDraft(original: document, rule: row)
        if number == 157 {
            draft.selectType("CIDR", wireGuard: wireGuard)
            #expect(draft.rule.destination.isEmpty)
            draft.rule.destination = "192.0.2.0/24"
            #expect(draft.validatedRule(wireGuard: wireGuard)?.type == "CIDR")
        } else if number == 164 {
            draft.selectAction("block")
            #expect(draft.validatedRule(wireGuard: wireGuard)?.action == "block")
        } else if number == 162 {
            #expect(row.type == "Domain")
            #expect(try row.validatedDestination() == "example.org")
            #expect(row.isSupported(wireGuard: wireGuard))
        } else if number == 163 {
            #expect(row.type == "GeoSite")
            #expect(!row.isSupported(wireGuard: wireGuard))
        }
        try await captureRoutingFixture(
            RoutingRowEditor(draft: draft, wireGuard: wireGuard,
                             catalog: { _ in [] }, installed: { _ in nil }, t: translation,
                             save: { _ in Issue.record("Rendering must not modify the rule") }),
            number: number, size: NSSize(width: 470, height: 280), suffix: suffix, locale: locale
        )
    } else {
        try await captureRoutingFixture(
            RoutingSection(document: .constant(document), wireGuard: wireGuard,
                           allowedIPs: allowedIPs,
                           t: translation, showsRuleHelp: [155, 165, 166].contains(number)).padding(),
            number: number, size: NSSize(width: 680, height: number == 166 ? 620 : number == 165 ? 500 : 420),
            suffix: suffix, expectedRows: [155, 165].contains(number) ? 1 : number == 170 ? 0 : nil, locale: locale
        )
    }
}

@MainActor func captureRoutingFixture<Content: View>(_ content: Content, number: Int, size: NSSize, suffix: String = "", expectedRows: Int? = nil, locale: Locale? = nil) async throws {
    let root = content.frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(.white)
        .environment(\.colorScheme, .light)
        .transformEnvironment(\.locale) { if let locale { $0 = locale } }
    let host = NSHostingView(rootView: root)
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    if let expectedRows {
        let deadline = ContinuousClock.now + .seconds(2)
        while !routingRowsAreReady(in: host, count: expectedRows), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        try #require(routingRowsAreReady(in: host, count: expectedRows),
                     "The native table must materialize all \(expectedRows) rows before capture")
    }
    #expect(!window.isVisible)
    host.displayIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= Int(size.width))
    #expect(bitmap.pixelsHigh >= Int(size.height))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A10_RENDER_DIR"] {
        let file = URL(fileURLWithPath: output, isDirectory: true).appending(path: "a10-light-\(number)\(suffix).png")
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: file, options: .atomic)
    }
}


@MainActor private func routingRowsAreReady(in view: NSView, count: Int) -> Bool {
    guard let table = routingNativeTable(in: view), table.numberOfRows == count else { return false }
    return (0..<count).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false) != nil }
}

@MainActor private func routingNativeTable(in view: NSView) -> NSTableView? {
    if let table = view as? NSTableView { return table }
    return view.subviews.lazy.compactMap { routingNativeTable(in: $0) }.first
}
