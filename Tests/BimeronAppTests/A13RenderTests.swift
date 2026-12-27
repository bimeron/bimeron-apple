import AppKit
import BimeronDaemon
import BimeronModel
import BimeronStatistics
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: [9, 10, 11, 201, 202, 213, 216], ["en", "ru"])
@MainActor func renderA13LightFixture(frame: Int, language: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A13_RENDER_DIR"], !output.isEmpty else {
        print("A13 frame \(frame): PNG not generated (BIMERON_A13_RENDER_DIR is unset or empty).")
        return
    }
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let component = (9...11).contains(frame) ? "ping-component-" : ""
    let file = directory.appending(path: "a13-light-\(component)\(frame)\(language == "en" ? "" : "-ru").png")
    let locale = Locale(identifier: language == "ru" ? "ru_RU" : "en_US")
    let translate: (String) -> String = { Localization.text($0, language: language) }

    switch frame {
    case 9...11:
        let state: EndpointLatency.State = frame == 9 ? .pending : frame == 10 ? .measured(.milliseconds(41)) : .unavailable
        let view = StatisticsLatencyView(state: state, locale: locale, translate: translate, refresh: {})
            .padding()
        try captureA13(view, size: NSSize(width: 240, height: 72), to: file)
    case 201, 202:
        let settings = try IsolatedAppSettings()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let connection = CoreConnection(client: DaemonClient(exchange: { _ in
            Issue.record("Rendering must not send requests")
            throw DaemonError.unavailable
        }), launch: { Issue.record("Rendering must not launch Core") })
        let model = AppModel(library: ProfileLibrary(directory: root), coreCLI: nil,
                             defaults: settings.defaults, preferredLanguages: [language], connection: connection)
        if frame == 201 {
            for event in ["Core status unknown", "Core ready", "Connecting…", "Connected"] {
                model.record(event)
            }
        }
        try captureA13(LogView(model: model), size: NSSize(width: 640, height: 500), to: file)
    case 213, 216:
        var observations = SessionObservations()
        if frame == 216 {
            let identity = ConnectionStatistics.Identity(instance: "fixture", session: "session")
            let counters = ConnectionStatistics.Counters(bytesUp: 0, bytesDown: 0)
            let details = SessionObservations.Details(tcp: 0, udp: 0, dns: 0, routes: 0,
                tcpActive: 0, tcpFailed: 0, udpActive: 0, udpFailed: 0, dnsFailed: 0,
                routedProxy: 0, routedDirect: 0, routedBlock: 0)
            for instant in [Duration.zero, .seconds(1)] {
                _ = observations.observe(identity: identity, counters: counters, details: details,
                                         endpoint: nil, at: instant)
            }
        }
        let view = StatisticsView(snapshot: observations.statistics, translate: translate,
                                  locale: locale, details: observations.details)
            .padding()
        try captureA13(view, size: NSSize(width: 520, height: 390), to: file)
    default:
        Issue.record("Unexpected fixture frame")
    }
}

@MainActor private func captureA13<Content: View>(_ view: Content, size: NSSize, to file: URL) throws {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
        .background(.white).environment(\.colorScheme, .light))
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: file, options: .atomic)
}

@Test @MainActor func renderA13OpenLogReviewAfterClear() throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A13_RENDER_DIR"], !output.isEmpty else {
        print("A13 log review: PNG not generated (BIMERON_A13_RENDER_DIR is unset or empty).")
        return
    }
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    model.record(DiagnosticEvent(source: .gui, kind: .profileSave, outcome: .success, attemptID: nil))
    let log = LogView(model: model)
    let snapshot = try #require(log.snapshotForExport())
    log.clear()
    #expect(model.log.isEmpty)
    let review = DiagnosticExportView(model: model, snapshot: snapshot, format: .eventLog)
    try captureA13(review, size: NSSize(width: 660, height: 520),
                   to: directory.appending(path: "a13-light-log-review-after-clear.png"))
}
