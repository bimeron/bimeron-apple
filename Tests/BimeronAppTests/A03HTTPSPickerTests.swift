import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func addProfileHTTPSMenuDispatchesNativeSelection(_ language: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("The HTTPS picker must not contact the daemon")
        throw DaemonError.unavailable
    }), launch: { Issue.record("The HTTPS picker must not launch Core") })
    let model = AppModel(library: ProfileLibrary(directory: root), coreCLI: nil,
                         defaults: settings.defaults, preferredLanguages: [language], connection: connection)
    let transport = SubscriptionController { _, _, _, _ in
        Issue.record("Selecting a purpose must not start a download")
        throw SubscriptionFailure.network
    }
    var draft = AddProfileDraft()
    draft.input = "https://fixture.invalid/list"
    let host = NSHostingView(rootView: AddProfileView(model: model, initialDraft: draft,
                                                     observesLiveInput: false, subscriptionController: transport)
        .environment(\.colorScheme, .light))
    let frame = NSRect(x: 0, y: 0, width: 520, height: 320)
    host.frame = frame
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    let label = model.t("HTTPS link type")

    func findPicker(in view: NSView) -> NSPopUpButton? {
        if let picker = view as? NSPopUpButton, picker.accessibilityLabel() == label { return picker }
        return view.subviews.lazy.compactMap { findPicker(in: $0) }.first
    }

    func settle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()
    }

    await settle()
    let initial = try #require(findPicker(in: host))
    let titles = ["Choose a purpose", "Subscription", "Proxy"].map(model.t)
    #expect(initial.itemTitles == titles)
    #expect(initial.titleOfSelectedItem == titles[0])

    for (index, suffix) in [(1, "subscription"), (2, "proxy")] {
        let picker = try #require(findPicker(in: host))
        let menu = try #require(picker.menu)
        menu.performActionForItem(at: index)
        await settle()
        #expect(try #require(findPicker(in: host)).titleOfSelectedItem == titles[index])
        #expect(!window.isVisible && !window.isKeyWindow)
        if let output = ProcessInfo.processInfo.environment["BIMERON_A03_RENDER_DIR"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try png.write(to: directory.appending(path: "a03-https-\(language)-\(suffix).png"), options: .atomic)
        }
    }
}
