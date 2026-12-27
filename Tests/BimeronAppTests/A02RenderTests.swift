import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["empty", "populated", "selected"])
@MainActor func renderA02LightFixture(libraryState: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Rendering must not send requests")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Rendering must not launch Core") })
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         preferredLanguages: ["ru"], connection: connection)
    if libraryState != "empty" {
        for name in ["Atlas", "Beacon"] {
            _ = try await library.add(ConfigDocument.new(name: name, key: "socks5://localhost:1080"))
        }
    }
    await model.load()
    if libraryState == "selected" { model.selectedID = try #require(model.profiles.first?.id) }
    let profiles = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {})
        .frame(width: 640, height: 600)
        .environment(\.colorScheme, .light)
    let menu = VStack(alignment: .leading) { MenuBarContent(model: model) }
        .padding()
        .environment(\.colorScheme, .light)
    let profilesImage = try #require(ImageRenderer(content: profiles).cgImage)
    let menuImage = try #require(ImageRenderer(content: menu).cgImage)
    if let output = ProcessInfo.processInfo.environment["BIMERON_A02_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        for (surface, image) in [("profiles", profilesImage), ("menu", menuImage)] {
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: directory.appending(path: "a02-light-\(surface)-\(libraryState).png"), options: .atomic)
        }
    }
    if let output = ProcessInfo.processInfo.environment["BIMERON_A02_RENDER_DIR"] {
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try saveHosted(profiles, size: NSSize(width: 640, height: 600),
                       to: directory.appending(path: "a02-hosted-profiles-\(libraryState).png"))
        try saveHosted(menu, size: NSSize(width: 350, height: 360),
                       to: directory.appending(path: "a02-hosted-menu-\(libraryState).png"))
    }
    #expect(model.vpnCommand == nil)
}


@MainActor private func saveHosted<Content: View>(_ content: Content, size: NSSize, to file: URL) throws {
    let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height).background(.white))
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: file, options: .atomic)
}
