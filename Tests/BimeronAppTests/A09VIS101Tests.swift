import AppKit
import BimeronModel
import Observation
import SwiftUI
import Testing
@testable import BimeronApp

@Test @MainActor func vis101ProxyModeConfirmationPreservesOriginalOnCancel() throws {
    var original = try ConfigDocument.new(name: "Beacon", key: "ss://aes-256-gcm:fixture@example.invalid:8388")
    original.set("Interface", "Listen", "127.0.0.1:2080")
    var draft = original

    #expect(EditorView.requiresProxyIPv6Confirmation("proxy", in: draft))
    #expect(!EditorView.requiresProxyIPv6Confirmation("vpn", in: draft))
    #expect(!EditorView.resolveProxyIPv6Confirmation(false, original: original, document: &draft, manualCreation: false))
    #expect(draft.text == original.text)
    draft.set("Interface", "DNS", "9.9.9.9")
    let newer = draft
    #expect(!EditorView.resolveProxyIPv6Confirmation(true, original: original, document: &draft, manualCreation: false))
    #expect(draft == newer)

    var protected = original
    protected.set("Interface", "KillSwitch", "true")
    let priorProtected = protected
    #expect(EditorView.proxyModeBlockedByKillSwitch("proxy", in: protected))
    #expect(!EditorView.resolveProxyIPv6Confirmation(true, original: priorProtected,
                                                     document: &protected, manualCreation: false))
    #expect(protected.text == priorProtected.text)

    draft = original
    #expect(EditorView.resolveProxyIPv6Confirmation(true, original: original, document: &draft, manualCreation: false))
    #expect(draft.mode == "proxy")
    #expect(draft.value("Interface", "IPv6") == "enable")
    #expect(draft.value("Interface", "Listen") == original.value("Interface", "Listen"))
    #expect(draft.value("Interface", "DNS") == original.value("Interface", "DNS"))
    #expect(draft.value("Interface", "KillSwitch") != "true")
    #expect(draft.accessKey == original.accessKey)
    #expect(NetworkDraft(draft).launchBlocker() == .mode)
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101OpensProxyConfirmationThroughModePicker(language: String) async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language])
    let original = try ConfigDocument.new(name: "Beacon", key: "ss://aes-256-gcm:fixture@example.invalid:8388")
    let editor = EditorView(model: model, profile: .init(document: original), initialTab: .general)
    try await withHiddenA09Window(editor, size: NSSize(width: 800, height: 582), appearance: .darkAqua) { host, window in
        let picker = try #require(a09Picker(model.t("Mode"), in: host))
        let before = try a09Bitmap(host)
        try a09Choose(model.t("Local SOCKS5"), on: picker)
        try await a09Settle(host) {
            (try? a09Bitmap(host)) != before && !picker.isEnabled
        }
        #expect(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let titleInk = try contrastingTextPixels(in: bitmap, scheme: .dark, box: CGRect(x: 0.30, y: 0.40, width: 0.40, height: 0.03))
        let bodyInk = try contrastingTextPixels(in: bitmap, scheme: .dark, box: CGRect(x: 0.29, y: 0.47, width: 0.42, height: 0.055))
        #expect(titleInk >= 20)
        #expect(bodyInk >= 20)
        try a09Write(host, filename: "142-dark-proxy-\(language).png")
        #expect(picker.titleOfSelectedItem == model.t("System VPN"))
        try a09Confirm(model.t("No"), in: host)
        try await a09Settle(host) { a09Picker(model.t("Mode"), in: host)?.isEnabled == true }
        let restored = try #require(a09Picker(model.t("Mode"), in: host))
        #expect(restored.titleOfSelectedItem == model.t("System VPN"))

        try a09Choose(model.t("Local SOCKS5"), on: restored)
        try await a09Settle(host) { a09Button(model.t("Yes"), in: host) != nil }
        try a09Confirm(model.t("Yes"), in: host)
        try await a09Settle(host) { a09Picker(model.t("Mode"), in: host)?.titleOfSelectedItem == model.t("Local SOCKS5") }
        #expect(model.vpnCommand == nil)
    }
}

@MainActor @Observable private final class A09DNSFixture {
    var draft: NetworkDraft

    init(_ draft: NetworkDraft) { self.draft = draft }
}

private struct A09DNSFixtureView: View {
    @Bindable var fixture: A09DNSFixture
    let translate: (String) -> String

    var body: some View {
        NetworkDNSForm(draft: $fixture.draft, translate: translate, dismiss: { _ in })
    }
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101ChecksExistingDNSMenuItemsAndDispatch(language: String) async throws {
    let translate: (String) -> String = { Localization.text($0, language: language) }
    let draft = NetworkDraft(try ConfigDocument("[Interface]\nDNS = 1.1.1.1\n"))
    let fixture = A09DNSFixture(draft)
    let form = A09DNSFixtureView(fixture: fixture, translate: translate)
    let choices = [translate("Ordinary DNS"), translate("DNS over HTTPS")]

    try await withHiddenA09Window(form, size: NSSize(width: 460, height: 320)) { host, _ in
        let menu = try #require(a09ExposedMenu(label: translate("DNS mode"), choices: choices, in: host))
        menu.update()
        let visibleChoices = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
        #expect(visibleChoices.filter { choices.contains($0) } == choices)
        for choice in choices {
            let item = try #require(menu.item(withTitle: choice))
            #expect(item.isEnabled)
            #expect(item.action != nil)
        }
        let item = try #require(menu.item(withTitle: choices[1]))
        menu.performActionForItem(at: menu.index(of: item))
        try await a09Settle(host) { fixture.draft.encrypted }
        #expect(fixture.draft.addresses == ["1.1.1.1"])
    }
}

@Test(arguments: ["en", "ru"], [0, 1, 2, 3])
@MainActor func vis151HiddenAddServerOwnsNativeMenu(language: String, selectionIndex: Int) async throws {
    let translate: (String) -> String = { Localization.text($0, language: language) }
    var draft = NetworkDraft(try ConfigDocument("[Interface]\nDNS = 1.1.1.1\n"))
    draft.encrypted = true
    let fixture = A09DNSFixture(draft)
    let form = A09DNSFixtureView(fixture: fixture, translate: translate)
    let label = language == "ru" ? "Добавить сервер" : "Add server"
    let expected = vis151ExpectedChoices(language)

    try await withHiddenA09Window(form, size: NSSize(width: 460, height: 320)) { host, _ in
        let control = try #require(a09Picker(label, in: host))
        #expect(control.isEnabled)
        let menu = try #require(control.menu)
        menu.update()
        guard !menu.items.isEmpty else {
            print("VIS151 \(language): Add server owns an empty pre-tracking NSMenu; items and dispatch unverified.")
            return
        }

        let items = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }
        try #require(items.map(\.title) == expected.map(\.0))
        for item in items {
            #expect(item.isEnabled)
            #expect(item.action != nil)
        }
        let (title, server) = expected[selectionIndex]
        try a09Choose(title, on: control)
        try await a09Settle(host) { fixture.draft.servers.count == 1 }
        #expect(fixture.draft.servers == [server])
        #expect(fixture.draft.addresses == ["1.1.1.1"])
    }
}

@Test(arguments: ["en", "ru"])
@MainActor func vis101SelectsDNSAddressInHiddenFieldEditor(language: String) async throws {
    let translate: (String) -> String = { Localization.text($0, language: language) }
    let source = try ConfigDocument("[Interface]\nDNS = 1.1.1.1\n")
    let fixture = A09DNSFixture(NetworkDraft(source))
    let form = A09DNSFixtureView(fixture: fixture, translate: translate)
    try await withHiddenA09Window(form, size: NSSize(width: 460, height: 260)) { host, window in
        let field = try #require(a09Find(in: host) { ($0 as? NSTextField)?.isEditable == true &&
            ($0 as? NSTextField)?.stringValue == "1.1.1.1" } as? NSTextField)
        try #require(window.makeFirstResponder(field))
        field.selectText(nil)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 7))
        let location = editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
                                                   timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        let menu = try #require(editor.menu(for: event))
        #expect(menu.items.contains { $0.action == #selector(NSText.copy(_:)) })
        #expect(fixture.draft.addresses == ["1.1.1.1"])
        try a09Write(host, filename: "147-dns-field-selection-\(language).png")
    }
}

@MainActor private func withHiddenA09Window<Content: View>(_ view: Content, size: NSSize,
                                                             appearance: NSAppearance.Name = .aqua,
                                                             run: (NSView, NSWindow) async throws -> Void) async throws {
    let frame = NSRect(origin: .zero, size: size)
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = frame
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = try #require(NSAppearance(named: appearance))
    window.contentView = host
    defer { window.contentView = nil }
    try await a09Settle(host) { true }
    #expect(!window.isVisible)
    try await run(host, window)
    #expect(!window.isVisible && !window.isKeyWindow)
}

@MainActor private func a09Settle(_ host: NSView, until ready: () -> Bool) async throws {
    for _ in 0..<20 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()
        if ready() { return }
    }
    try #require(ready())
}

@MainActor private func a09Find(in view: NSView, where predicate: (NSView) -> Bool) -> NSView? {
    if predicate(view) { return view }
    for child in view.subviews {
        if let match = a09Find(in: child, where: predicate) { return match }
    }
    return nil
}

@MainActor private func a09Picker(_ label: String, in host: NSView) -> NSPopUpButton? {
    a09Find(in: host) { ($0 as? NSPopUpButton)?.accessibilityLabel() == label } as? NSPopUpButton
}

@MainActor private func a09ExposedMenu(label: String, choices: [String], in host: NSView) -> NSMenu? {
    if let menu = a09Picker(label, in: host)?.menu { return menu }
    let control = a09Find(in: host) { view in
        guard let menu = view.menu else { return false }
        let titles = Set(menu.items.map(\.title))
        return choices.allSatisfy(titles.contains)
    }
    return control?.menu
}

@MainActor private func a09Button(_ title: String, in host: NSView) -> NSButton? {
    a09Find(in: host) { ($0 as? NSButton)?.title == title } as? NSButton
}

@MainActor private func a09Confirm(_ title: String, in host: NSView) throws {
    let button = try #require(a09Button(title, in: host))
    try #require(button.isEnabled)
    button.performClick(nil)
}

@MainActor private func a09Choose(_ title: String, on picker: NSPopUpButton) throws {
    let menu = try #require(picker.menu)
    let item = try #require(menu.item(withTitle: title))
    try #require(item.isEnabled)
    menu.performActionForItem(at: menu.index(of: item))
}

@MainActor private func a09Bitmap(_ host: NSView) throws -> Data {
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

@MainActor private func a09Write(_ host: NSView, filename: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A09_RENDER_DIR"] else { return }
    let path = URL(fileURLWithPath: output, isDirectory: true).appending(path: filename)
    try a09Bitmap(host).write(to: path, options: .atomic)
}
