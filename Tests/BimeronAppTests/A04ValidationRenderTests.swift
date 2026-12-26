import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp
@testable import BimeronCoreCLI

@Test(arguments: ["en", "ru"])
@MainActor func renderA04RejectedSaveAndDetails(language: String) async throws {
    guard language == "en" || ProcessInfo.processInfo.environment["BIMERON_A04_RENDER_DIR"] != nil else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appending(path: "reject.sh")
    let privateOutput = "fixture-secret-from-validator"
    try Data("test \"$1\" = validate || exit 2\nprintf '%s' '\(privateOutput)' >&2\nexit 1\n".utf8).write(to: script)
    let library = ProfileLibrary(directory: root.appending(path: "profiles"))
    let original = try await library.add(ConfigDocument.new(name: "Original", key: "socks5://example.invalid:1080"))
    var edited = original
    edited.document.set("Profile", "Name", "Draft")
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let model = AppModel(library: library, coreCLI: CoreCLI(testShellScript: script, timeout: .seconds(2)),
                         defaults: settings.defaults, preferredLanguages: [language], connection: connection)

    #expect(!(await model.save(edited, original: original)))
    #expect((try await library.load()).profiles.first?.document.text == original.document.text)
    let feedback = EditorView.saveFailureFeedback(model.alertMessage, translate: model.t)
    #expect(feedback.message == model.t("Core rejected the configuration"))
    #expect(!feedback.message.contains(privateOutput))
    #expect(!feedback.details.contains(privateOutput))

    let outputPath = ProcessInfo.processInfo.environment["BIMERON_A04_RENDER_DIR"]
    for (name, expanded) in [("validation", false), ("validation-details", true)] {
        let view = EditorValidationFeedback(message: feedback.message, details: feedback.details,
                                            expanded: .constant(expanded), translate: model.t)
            .padding()
            .frame(width: 520, height: 130, alignment: .topLeading)
            .background(.white)
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 130)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        if let outputPath {
            let directory = URL(fileURLWithPath: outputPath, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: "a04-light-\(name)\(language == "en" ? "" : "-ru").png"), options: .atomic)
        }
    }
}

@Test @MainActor func protocolFormOrderKeepsUnknownFieldsAndPlacesTransportBeforeDependents() {
    #expect(EditorView.protocolFieldOrder(["SNI", "Flow", "Network", "Security", "Future"], for: .vless)
            == ["Network", "Security", "Flow", "SNI", "Future"])
    #expect(EditorView.protocolFieldOrder(["MASQUEPath", "CAFile", "ServerName"], for: .masque)
            == ["ServerName", "CAFile", "MASQUEPath"])
    #expect(EditorView.creationTitle(.naiveH2) == "Naive HTTPS")
    #expect(EditorView.tabOrder(access: .trojan, showsProtocolTab: true) == [.general, .network, .routing, .upstream, .raw])
    #expect(EditorView.tabOrder(access: .vless, showsProtocolTab: true) == [.general, .upstream, .network, .routing, .raw])
    #expect(EditorView.tabOrder(access: .socks5, showsProtocolTab: false) == [.general, .network, .routing, .raw])
}
