import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [
    "36-download", "37-download-error", "38-refresh", "39-current", "40-manual",
    "41-interval", "42-daily", "43-url-error", "44-update-now", "45-refresh-error",
    "47-open", "48-selected", "49-selection-summary", "50-source"
], ["en", "ru"])
@MainActor
func renderA07LightFixture(state: String, language: String) async throws {
    guard language == "en" || ProcessInfo.processInfo.environment["BIMERON_A07_RENDER_DIR"] != nil else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let model = AppModel(library: ProfileLibrary(directory: root.appending(path: "profiles")),
                         coreCLI: nil, defaults: settings.defaults, preferredLanguages: [language],
                         connection: connection)
    #expect(model.language == language)
    let store = try LocalXrayStore(directory: root.appending(path: "xray"))
    let url = try #require(URL(string: "https://example.invalid/fixture"))
    let bytes = Data("""
    [
      {"remarks":"Cedar","dns":{"servers":["https://dns.invalid"]},"outbounds":[{"protocol":"vless"}]},
      {"remarks":"Delta","dns":{"servers":["https://dns.invalid"]},"outbounds":[{"protocol":"vless"}]},
      null
    ]
    """.utf8)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var schedule = SubscriptionSchedule()
    switch state {
    case "41-interval": schedule.change(to: .hourly, at: now)
    case "42-daily", "43-url-error", "44-update-now", "45-refresh-error", "50-source":
        schedule.change(to: .daily, at: now)
    default: break
    }
    let metadata = try SubscriptionMetadata(url: url, schedule: schedule)
    var snapshot = try await store.refresh(bytes, name: "Atlas", metadata: metadata, at: now)
    if ["48-selected", "49-selection-summary", "50-source"].contains(state) {
        snapshot = try await store.select(0, in: snapshot)
    }

    let content: AnyView
    let size: NSSize
    switch state {
    case "36-download", "38-refresh":
        let title = state == "38-refresh" ? "Validating subscription…" : "Downloading subscription"
        content = AnyView(SubscriptionTransferStatus(model: model, received: 128,
                                                     total: state == "38-refresh" ? nil : 256,
                                                     consent: SubscriptionConsent(), title: title, cancel: {})
            .padding())
        size = NSSize(width: state == "38-refresh" ? 402 : 442, height: 126)
    case "37-download-error":
        content = AnyView(SubscriptionMessage(text: model.t(SubscriptionController.message(for: SubscriptionFailure.timeout)),
                                              warning: true).padding())
        size = NSSize(width: 363, height: 105)
    default:
        let issue: String?
        switch state {
        case "43-url-error": issue = model.t(SubscriptionController.message(for: SubscriptionFailure.invalidURL))
        default: issue = nil
        }
        let notice = state == "39-current"
            ? SubscriptionView.RefreshNotice(url: url, version: snapshot.source.version,
                                             message: "The subscription is up to date.") : nil
        content = AnyView(SubscriptionView(model: model, store: store, onChange: {}, snapshot: snapshot,
                                           showingEntries: ["47-open", "48-selected"].contains(state),
                                           draftURL: state == "43-url-error" ? "invalid" : nil,
                                           issue: issue, refreshNotice: notice,
                                           initialDownloadVisible: state == "44-update-now",
                                           refreshError: state == "45-refresh-error"
                                             ? model.t(SubscriptionController.message(for: SubscriptionFailure.invalidResponse)) : nil,
                                           showingIntervals: state == "41-interval"))
        size = NSSize(width: 540, height: 480)
    }

    let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height)
        .background(.white).environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: language)))
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= Int(size.width))
    #expect(bitmap.pixelsHigh >= Int(size.height))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A07_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try png.write(to: directory.appending(path: "a07-light-\(state)\(language == "en" ? "" : "-ru").png"), options: .atomic)
    }
}
