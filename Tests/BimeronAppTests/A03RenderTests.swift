import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [12, 13, 14, 15, 16, 17, 18, 19, 20, 22, 23, 24, 25, 26, 27, 36, 37], ["ru", "en"])
@MainActor func renderA03LightFixture(number: Int, language: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A03_RENDER_DIR"] else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let model = AppModel(library: ProfileLibrary(directory: root), coreCLI: nil,
                         defaults: settings.defaults, preferredLanguages: [language], connection: connection)

    #expect(model.language == language)

    var draft = AddProfileDraft()
    var clipboard: String?
    var preview: SubscriptionController.ImportPreview?
    let https = "https://example.invalid"
    switch number {
    case 14:
        clipboard = https
        draft.input = https
    case 15: draft.input = "invalid"
    case 16: draft.input = "ss://aes-256-gcm:demo-only@example.invalid:443"
    case 17:
        draft.input = "socks5://192.0.2.1:1080"
        clipboard = draft.input
    case 18: draft.input = "ssh://atlas@example.invalid:22"
    case 19: draft.input = "/tmp/Atlas.json"
    case 20: draft.input = https
    case 22, 23, 36, 37:
        draft.input = number == 22 ? https + "/list" : https
        if number == 23 { #expect(draft.action == nil) }
        draft.purpose = .subscription
        if number != 23 { draft.name = "Atlas" }
    case 24:
        draft.input = "https://demo:demo@example.invalid:443"
        draft.purpose = .proxy
    case 26, 27:
        preview = .init(id: UUID(), entries: importCollisionEntries)
    default: break
    }

    let content = Group {
        if number == 13 {
            AddProfileView.helpContent(translate: model.t, wireGuardText: .constant(false), createWireGuard: {})
        } else if number == 25 {
            SubscriptionTransferStatus(model: model, received: 24, total: 64,
                                       consent: SubscriptionConsent(), title: AddProfileView.subscriptionProgressTitle, cancel: {})
                .frame(width: 350)
                .padding(24)
        } else {
            AddProfileView(model: model, initialDraft: draft, clipboardSuggestion: clipboard,
                           importPreview: preview, initiallyShowsImportDetails: number == 27,
                           initialDownloadError: number == 37 ? .timeout : nil,
                           fixtureDownload: number == 36, observesLiveInput: false)
        }
    }
    .environment(\.colorScheme, .light)
    .environment(\.locale, Locale(identifier: language))
    let host = NSHostingView(rootView: content.background(.white))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    #expect(host.bounds.width > 0 && host.bounds.height > 0)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try png.write(to: directory.appending(path: "a03-light-\(number)\(language == "ru" ? "" : "-en").png"), options: .atomic)
    #expect(model.vpnCommand == nil)
}

private let importCollisionEntries: [LocalXraySource.Entry] = [
    .init(remarks: "Cedar"), .init(remarks: "Cedar"), .init(remarks: "1. Cedar"), .init(remarks: nil)
]

@Test @MainActor func importEntryTitlesDistinguishNumberedNamesAndDuplicates() {
    let titles = importCollisionEntries.enumerated().map { index, entry in
        AddProfileView.importEntryTitle(entry, at: index)
    }
    #expect(titles == ["1. Cedar", "2. Cedar", "3. 1. Cedar", "4. Xray"])
}

@Test(arguments: [
    "Atlas https://example.invalid/list",
    "Atlas HtTpS://example.invalid/list",
    "Atlas http://example.invalid/list?token=fixture-only"
])
@MainActor func subscriptionPreviewTitlesHideEmbeddedURLs(_ remarks: String) {
    let entry = LocalXraySource.Entry(remarks: remarks)
    #expect(AddProfileView.importEntryTitle(entry, at: 0) == "1. Xray")
    #expect(LocalXrayView.displayName(remarks) == "Xray")
    #expect(entry.remarks == remarks)
    #expect(LocalXrayView.displayName("Atlas") == "Atlas")
}
