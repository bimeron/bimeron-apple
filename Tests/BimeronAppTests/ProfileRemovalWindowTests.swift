import AppKit
import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"], ["Beacon", "Atlas"])
@MainActor func profileRemovalUsesNativeButtonsInAnInvisibleWindow(language: String, name: String) async throws {
    let settings = try IsolatedAppSettings()
    let vpn = TunnelFixture()
    vpn.active = false
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language], vpn: vpn)
    let original = try await model.library.add(ConfigDocument.new(name: name, key: "socks5://192.0.2.1:1080"))
    let directory = await model.library.file(for: original.id).deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: directory) }
    let other = try await model.library.add(ConfigDocument.new(name: name, key: "socks5://192.0.2.2:1080"))
    await model.load(selecting: original.id)

    let number = name == "Beacon" ? 29 : 30
    for confirm in [false, true] {
        let buttonAction = RemovalButtonAction()
        var presented = false
        MainWindow.confirmDelete(model: model) { alert, completion in
            presented = true
            #expect(model.showDeleteDialog)
            #expect(alert.informativeText == name)
            #expect(alert.messageText == Localization.text("Remove profile?", language: language))
            #expect(alert.buttons.map(\.keyEquivalent) == ["\r", "\u{1b}"])
            alert.layout()
            #expect(!alert.window.isVisible)
            #expect(!alert.window.isKeyWindow)

            if !confirm, let output = ProcessInfo.processInfo.environment["BIMERON_A02_RENDER_DIR"],
               let content = alert.window.contentView,
               let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.layoutSubtreeIfNeeded()
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let file = URL(fileURLWithPath: output, isDirectory: true)
                    .appending(path: "a02-vis101-\(number)-\(language).png")
                do {
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
                } catch {
                    Issue.record("Could not save confirmation: \(error)")
                }
            }

            // The test replaces only the modal runner. The NSAlert button still dispatches an AppKit action.
            let response: NSApplication.ModalResponse = confirm ? .alertFirstButtonReturn : .alertSecondButtonReturn
            let button = alert.buttons[confirm ? 0 : 1]
            buttonAction.complete = { completion(response) }
            button.target = buttonAction
            button.action = #selector(RemovalButtonAction.pressed(_:))
            button.performClick(nil)
            #expect(buttonAction.count == 1)
        }
        try #require(presented)
        await buttonAction.task?.value
        #expect(!model.showDeleteDialog)
        let storedIDs = Set(try await model.library.load().profiles.map(\.id))
        #expect(storedIDs == (confirm ? [other.id] : [original.id, other.id]))
        #expect(model.canUndoDelete == confirm)
    }
    await model.undoDelete()
    #expect(vpn.calls.isEmpty)
    #expect(Set(try await model.library.load().profiles.map(\.id)) == [original.id, other.id])
}

@MainActor private final class RemovalButtonAction: NSObject {
    var complete: (() -> Task<Void, Never>?)?
    var task: Task<Void, Never>?
    private(set) var count = 0

    @objc func pressed(_ sender: NSButton) {
        count += 1
        task = complete?()
    }
}
