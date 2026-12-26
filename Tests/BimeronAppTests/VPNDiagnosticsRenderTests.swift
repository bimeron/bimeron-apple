import AppKit
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["205-unavailable", "206-quick", "207-series", "208-stopping",
                  "209-recovery-unavailable", "210-timeout", "211-completed-without-verdict",
                  "212-empty-details", "215-partial-report", "217-connected-snapshot",
                  "205-unavailable-ru", "206-quick-ru", "207-series-ru", "208-stopping-ru",
                  "212-empty-details-ru", "215-partial-report-ru", "217-connected-snapshot-ru",
                  "209-recovery-unavailable-ru", "210-timeout-ru", "211-completed-without-verdict-ru",
                  "209-recovery-unavailable-min-en", "209-recovery-unavailable-min-ru"])
@MainActor func renderA14LightFixture(screen: String) async throws {
    let language = screen.hasSuffix("-ru") ? "ru" : "en"
    let translate: (String) -> String = { Localization.text($0, language: language) }
    let tab: VPNDiagnosticsTab = screen.hasPrefix("212") || screen.hasPrefix("215") ? .details : .check

    if screen.hasPrefix("205") || screen.hasPrefix("212") || screen.hasPrefix("217") {
        let data: Data? = screen.hasPrefix("217") ? Data("""
        {"version":1,"result":{"instance":"fixture","session":"current","attempt":1,"event_drops":0,
        "snapshot":{"status":{"State":"connected","Attempt":1,
        "Session":{"id":"current","active":true,"mode":"vpn"}}}}}
        """.utf8) : nil
        let state = VPNDiagnosticsSnapshotState()
        await state.refresh({ data }, translate: translate)
        let view = VPNDiagnosticsSnapshotView(snapshot: { data }, statistics: EmptyView(), translate: translate,
                                              selectedTab: tab, report: state)
        try saveA14HostedView(view, screen: screen)
        return
    }

    let binding = VPNCheck.Binding(instance: "fixture", session: "current", attempt: 1)
    let stamp = VPNCheck.Stamp(version: 1, binding: binding, id: "fixture-job", generation: 1, revision: 6, cursor: 9)
    let phase: VPNCheck.Phase = switch screen.prefix(3) {
    case "208": .stopping
    case "210", "211": .completed
    case "215": .stopped
    default: .running
    }
    let outcomes: [VPNCheck.DNS] = switch screen.prefix(3) {
    case "210": [.timeout]
    case "211": [.ipv4]
    case "215": [.ipv4, .timeout, .skipped]
    default: []
    }
    let job = VPNCheck(stamp: stamp, kind: screen.hasPrefix("206") ? .quick : .series,
                       phase: phase, progress: phase.active ? (screen.hasPrefix("206") ? 1 : 0.22) : nil, outcomes: outcomes)
    let model = VPNDiagnostics(binding: binding, client: .init(supportedChecks: Set(VPNCheck.Kind.allCases), snapshot: { _ in
        screen.hasPrefix("209") ? nil : job
    }, report: { _ in
        VPNReport(stamp: stamp, text: "Report schema 1, revision 6\njob_id: fixture-job\nseries_started\nseries_partial")
    }, start: { _, _, _ in
        Issue.record("Rendering must not start a check")
        return ""
    }, stop: { _ in
        Issue.record("Rendering must not stop a check")
    }))
    await model.refresh()
    let recovery = VPNRecovery(current: { .unavailable }, cleanup: { _ in
        Issue.record("Rendering must not perform cleanup")
    })
    if screen.hasPrefix("209") { await recovery.inspect() }
    let session = VPNDiagnosticsSession(model: model, recovery: recovery, openSettings: {
        Issue.record("Rendering must not open settings")
    })
    let settings = try IsolatedAppSettings()
    let app = try isolatedActionModel(settings: settings)
    app.language = language
    let profiles = ProfilesView(model: app, add: {}, edit: { _ in }, remove: {}, diagnosticsSession: session)
    let size = screen.contains("-min-") ? NSSize(width: 520, height: 390) : NSSize(width: 560, height: 420)
    try saveA14HostedView(profiles.diagnostics(selectedTab: tab), screen: screen, size: size)
}

@MainActor func saveA14HostedView<Content: View>(_ view: Content, screen: String,
                                               size: NSSize = NSSize(width: 560, height: 420)) throws {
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
    if let output = ProcessInfo.processInfo.environment["BIMERON_A14_RENDER_DIR"] {
        let file = URL(fileURLWithPath: output, isDirectory: true).appending(path: "a14-light-\(screen).png")
        try png.write(to: file, options: .atomic)
    }
}
