import AppKit
import BimeronModel
import Observation
import SwiftUI
import Testing
@testable import BimeronApp

func vis151ExpectedChoices(_ language: String) -> [(String, NetworkDraft.Server)] {
    [
        ("Cloudflare", .init(url: "https://cloudflare-dns.com/dns-query", bootstrap: "1.1.1.1, 1.0.0.1")),
        ("Google", .init(url: "https://dns.google/dns-query", bootstrap: "8.8.8.8, 8.8.4.4")),
        ("AdGuard DNS", .init(url: "https://dns.adguard-dns.com/dns-query", bootstrap: "94.140.14.14, 94.140.15.15")),
        (language == "ru" ? "Свой сервер…" : "Custom server…", .init())
    ]
}

@Test(arguments: ["en", "ru"])
@MainActor func vis151ServerMenuContractAndLimit(language: String) throws {
    let expected = vis151ExpectedChoices(language)
    let choices = NetworkDNSForm.serverMenuChoices { Localization.text($0, language: language) }
    try #require(choices.count == expected.count)
    #expect(choices.map(\.title) == expected.map(\.0))
    #expect(choices.map(\.preset) == expected.dropLast().map { Optional($0.1) } + [nil])

    for (index, choice) in choices.enumerated() {
        var servers: [NetworkDraft.Server] = []
        let binding = Binding(get: { servers }, set: { servers = $0 })
        #expect(choice.append(to: binding) == 0)
        #expect(servers == [expected[index].1])
    }

    var full: [NetworkDraft.Server] = []
    let binding = Binding(get: { full }, set: { full = $0 })
    for (index, choice) in choices.enumerated() {
        #expect(choice.append(to: binding) == index)
    }
    #expect(full == expected.map(\.1))
    for choice in choices {
        #expect(choice.append(to: binding) == nil)
        #expect(full == expected.map(\.1))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BIMERON_VIS151_TRACK_MENU"] == "1",
               "Requires the authorized isolated visible-menu slot"),
      arguments: ["en", "ru"], [0, 1, 2, 3])
@MainActor func vis151TracksExistingDoHMenuAndDispatches(language: String, selectionIndex: Int) async throws {
    let source = try ConfigDocument("[Interface]\nDNS = 1.1.1.1\n")
    let state = Vis151Draft(NetworkDraft(source))
    let translate: (String) -> String = { Localization.text($0, language: language) }
    let frame = NSRect(x: 0, y: 0, width: 460, height: 360)
    let host = NSHostingView(rootView: Vis151DNSForm(state: state, translate: translate)
        .frame(width: frame.width, height: frame.height).environment(\.colorScheme, .light))
    host.frame = frame
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    window.center()
    window.orderFront(nil)
    defer {
        window.orderOut(nil)
        window.contentView = nil
    }
    await vis151Layout(host)
    try #require(window.isVisible)
    #expect(!window.isKeyWindow)

    let label = language == "ru" ? "Добавить сервер" : "Add server"
    let expected = vis151ExpectedChoices(language)
    let selection = expected[selectionIndex].0

    let button = try #require(vis151Button(label, in: host))
    let menu = try #require(button.menu)
    let before = menu.items.count
    let observation = Vis151MenuObservation(button: button, originalMenu: menu)
    let timer = Timer(timeInterval: 0.2, repeats: false) { _ in
        MainActor.assumeIsolated {
            observation.inspectAndDispatch(selection)
        }
    }
    RunLoop.main.add(timer, forMode: .eventTracking)
    button.performClick(nil)
    timer.invalidate()

    let titles = try #require(observation.titles, "The existing Add server control did not enter menu tracking.")
    print("VIS151 \(language): \(before) pre-tracking items, \(titles.count) during tracking")
    #expect(titles == expected.map(\.0))
    #expect(observation.allEnabled)
    try #require(observation.dispatched)
    await vis151Layout(host)
    #expect(state.draft.servers == [expected[selectionIndex].1])
    #expect(state.draft.addresses == ["1.1.1.1"])
}

@MainActor @Observable private final class Vis151Draft {
    var draft: NetworkDraft

    init(_ draft: NetworkDraft) {
        self.draft = draft
        self.draft.encrypted = true
    }
}

private struct Vis151DNSForm: View {
    @Bindable var state: Vis151Draft
    let translate: (String) -> String

    var body: some View {
        NetworkDNSForm(draft: $state.draft, translate: translate, dismiss: { _ in })
    }
}

@MainActor private final class Vis151MenuObservation {
    private let button: NSPopUpButton
    private let originalMenu: NSMenu
    private(set) var titles: [String]?
    private(set) var allEnabled = false
    private(set) var dispatched = false

    init(button: NSPopUpButton, originalMenu: NSMenu) {
        self.button = button
        self.originalMenu = originalMenu
    }

    func inspectAndDispatch(_ selection: String) {
        let trackingMenu = button.menu ?? originalMenu
        defer { trackingMenu.cancelTrackingWithoutAnimation() }
        let items = trackingMenu.items.filter { !$0.isHidden && !$0.isSeparatorItem }
        titles = items.map(\.title)
        allEnabled = items.allSatisfy { $0.isEnabled && $0.action != nil }
        guard let item = items.first(where: { $0.title == selection }), item.isEnabled, item.action != nil else {
            return
        }
        trackingMenu.performActionForItem(at: trackingMenu.index(of: item))
        dispatched = true
    }
}

@MainActor private func vis151Layout(_ view: NSView) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.main.async { continuation.resume() }
    }
    view.layoutSubtreeIfNeeded()
}

@MainActor private func vis151Button(_ label: String, in view: NSView) -> NSPopUpButton? {
    if let button = view as? NSPopUpButton, button.accessibilityLabel() == label { return button }
    for subview in view.subviews {
        if let button = vis151Button(label, in: subview) { return button }
    }
    return nil
}
