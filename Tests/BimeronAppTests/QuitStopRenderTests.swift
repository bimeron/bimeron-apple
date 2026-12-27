import AppKit
import Foundation
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func renderQuitStopFailureAndDetails(language: String) async throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A01_RENDER_DIR"] else { return }
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    var captures: [(String, Data)] = []
    var stops = 0
    let failure = QuitStopFailure.stopFailedKey
    let translate: (String) -> String = { Localization.text($0, language: language) }
    let result = await AppDelegate.resolveQuit(.disconnect, stop: {
        stops += 1
        return failure
    }, recoveryReason: { nil }, retryBlock: { nil }, translate: translate, present: { alert in
        let collapsed = captures.isEmpty
        #expect(alert.informativeText.isEmpty == collapsed)
        #expect(alert.buttons.last?.title == translate("Retry"))
        alert.layout()
        let window = alert.window
        guard !window.isVisible, let content = window.contentView,
              let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            Issue.record("Expected an invisible native alert with renderable content")
            return .alertFirstButtonReturn
        }
        content.layoutSubtreeIfNeeded()
        content.cacheDisplay(in: content.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            Issue.record("Native alert content was not captured")
            return .alertFirstButtonReturn
        }
        captures.append((collapsed ? "237" : "238", data))
        return collapsed ? .alertSecondButtonReturn : .alertFirstButtonReturn
    })
    #expect(result == .error(failure))
    #expect(stops == 1)
    #expect(captures.count == 2)
    for (number, data) in captures {
        try data.write(to: directory.appending(path: "a01-light-\(number)-quit-\(language).png"), options: .atomic)
    }
}
