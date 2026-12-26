import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func renderA15LightAboutAndMenu(language: String) throws {
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let model = AppModel(library: ProfileLibrary(directory: directory), coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: [language], connection: connection)
    let versions = AboutVersions(info: ["CFBundleShortVersionString": "0.5.0",
                                        "CFBundleVersion": "1"], resources: nil)
    try renderA15(AboutView(model: model, versions: versions),
                  size: NSSize(width: 640, height: 600), name: language == "ru" ? "about-ru" : "about")
    try renderA15(AboutView(model: model, versions: versions),
                  size: NSSize(width: 530, height: 574), name: "about-\(language)-minimum")
    guard language == "en" else { return }
    try renderA15(SettingsView(model: model, quit: {}),
                  size: NSSize(width: 640, height: 600), name: "settings")
    try renderA15(VStack(alignment: .leading) { MenuBarContent(model: model) }.padding(),
                  size: NSSize(width: 350, height: 360), name: "menu")
}

@MainActor private func renderA15<Content: View>(_ view: Content, size: NSSize, name: String) throws {
    let host = NSHostingView(rootView: view
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(.white)
        .environment(\.colorScheme, .light))
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    if let output = ProcessInfo.processInfo.environment["BIMERON_A15_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try png.write(to: directory.appending(path: "a15-light-\(name).png"), options: .atomic)
    }
}
