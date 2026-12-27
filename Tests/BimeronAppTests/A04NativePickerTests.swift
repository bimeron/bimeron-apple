import AppKit
import BimeronDaemon
import BimeronModel
import SwiftUI
import Testing
@testable import BimeronApp
@testable import BimeronCoreCLI

@Test @MainActor func editorCreationProxyModeMaterializesMissingListener() throws {
    let original = try EditorProtocol.ss.document(name: "", values: [:])
    var draft = original
    EditorView.applyMode("vpn", to: &draft, manualCreation: true)
    #expect(draft.text == original.text)
    EditorView.applyMode("proxy", to: &draft, manualCreation: true)
    let raw = try ConfigDocument(draft.text)
    #expect(raw.mode == "proxy")
    #expect(raw.value("Interface", "Listen") == "127.0.0.1:1080")

    draft.remove("Interface", "Listen")
    let cleared = try ConfigDocument(draft.text)
    #expect(cleared.value("Interface", "Listen") == nil)
    #expect(EditorView.shadowsocksCreationListener(in: cleared).isEmpty)
    EditorView.applyMode("vpn", to: &draft, manualCreation: true)
    #expect(EditorView.shadowsocksCreationListener(in: draft) == "127.0.0.1:1080")
    #expect(draft.value("Interface", "Listen") == nil)

    draft = original
    draft.set("Interface", "Listen", "127.0.0.1:2080")
    EditorView.applyMode("proxy", to: &draft, manualCreation: true)
    #expect(draft.value("Interface", "Listen") == "127.0.0.1:2080")

    draft = original
    EditorView.applyMode("proxy", to: &draft, manualCreation: false)
    #expect(draft.mode == "proxy")
    #expect(draft.value("Interface", "Listen") == nil)
}

@Test func vis101EditorDiscardHandler() {
    var cancellation = EditorCancellation()
    var events: [String] = []
    func cancelSave() { events.append("cancel save") }
    func dismiss() { events.append("dismiss") }

    cancellation.request(hasChanges: true, cancelSave: cancelSave, dismiss: dismiss)
    #expect(cancellation.isConfirming)
    #expect(events == ["cancel save"])

    cancellation.keepEditing()
    #expect(!cancellation.isConfirming)
    #expect(events == ["cancel save"])

    cancellation.request(hasChanges: true, cancelSave: cancelSave, dismiss: dismiss)
    #expect(cancellation.isConfirming)
    cancellation.confirm(dismiss: dismiss)
    #expect(!cancellation.isConfirming)
    #expect(events == ["cancel save", "cancel save", "dismiss"])

    events.removeAll()
    cancellation.request(hasChanges: false, cancelSave: cancelSave, dismiss: dismiss)
    #expect(!cancellation.isConfirming)
    #expect(events == ["cancel save", "dismiss"])
}

@Test(arguments: ["en", "ru"])
@MainActor func editorNativeCreationPickersDispatchSelectionAndRestoreDraft(language: String) async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language])
    let document = try EditorProtocol.ss.document(name: "Fixture", values: [
        "Method": "aes-256-gcm", "Plugin": "v2ray-plugin", "PluginOpts": "path=/fixture;unknown=retain"
    ])
    try await withEditorPickerFixture(model: model, document: document, tab: .general,
                                     drafts: ProtocolDrafts(creationDocument: document)) { host in
        let protocols = try picker(model.t("Protocol"), in: host)
        let labels = try #require(protocols.menu).items.map(\.title)
        #expect(labels == EditorView.creationPickerChoices.map { model.t(EditorView.creationTitle($0)) })
        let cipher = try picker(model.t("Cipher"), in: host)
        #expect(try #require(cipher.menu).items.contains { $0.title == "2022-blake3-aes-256-gcm" })
        try choose("aes-128-gcm", on: cipher)
        try await settlePickerFixture(host)
        try saveVIS101EditorFrame(host, name: "068-cipher-action-\(language)")
        try choose("obfs-local", on: picker(model.t("Plugin"), in: host))
        try await settlePickerFixture(host)
        #expect(try picker(model.t("Cipher"), in: host).titleOfSelectedItem == "aes-128-gcm")
        #expect(try picker(model.t("Plugin"), in: host).titleOfSelectedItem == "obfs-local")
        try saveVIS101EditorFrame(host, name: "069-plugin-action-\(language)")
        try choose("VMess", on: picker(model.t("Protocol"), in: host))
        try await settlePickerFixture(host)
        #expect(try picker(model.t("Protocol"), in: host).titleOfSelectedItem == "VMess")
        try saveVIS101EditorFrame(host, name: "066-protocol-action-\(language)")
        try choose("Naive QUIC", on: picker(model.t("Protocol"), in: host))
        try await settlePickerFixture(host)
        #expect(try picker(model.t("Protocol"), in: host).titleOfSelectedItem == "Naive QUIC")
        try saveVIS101EditorFrame(host, name: "067-last-protocol-action-\(language)")
        try choose("Shadowsocks", on: picker(model.t("Protocol"), in: host))
        try await settlePickerFixture(host)
        #expect(try picker(model.t("Cipher"), in: host).titleOfSelectedItem == "aes-128-gcm")
        #expect(try picker(model.t("Plugin"), in: host).titleOfSelectedItem == "obfs-local")
    }
}

@Test(arguments: ["en", "ru"])
@MainActor func editorNativeVLESSMenuDisablesWebSocketRealityAndDispatchesValidItems(language: String) async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings, preferredLanguages: [language])
    let document = try EditorProtocol.vless.document(name: "Fixture", values: [
        "Network": "tcp", "Security": "reality"
    ])
    try await withEditorPickerFixture(model: model, document: document, tab: .upstream) { host in
        let transport = try picker(model.t("Transport"), in: host)
        let webSocket = try #require(transport.menu?.item(withTitle: "ws"))
        #expect(!webSocket.isEnabled)
        #expect(try picker(model.t("Security"), in: host).titleOfSelectedItem == "reality")
        try choose("xtls-rprx-vision", on: picker(model.t("Flow"), in: host))
        try await settlePickerFixture(host)
        try saveVIS101EditorFrame(host, name: "105-flow-action-\(language)")
        try choose("chrome", on: picker(model.t("Client fingerprint"), in: host))
        try await settlePickerFixture(host)
        try saveVIS101EditorFrame(host, name: "106-fingerprint-action-\(language)")
        try choose("tls", on: picker(model.t("Security"), in: host))
        try await settlePickerFixture(host)
        #expect(try picker(model.t("Security"), in: host).titleOfSelectedItem == "tls")
        #expect(try picker(model.t("Transport"), in: host).menu?.item(withTitle: "ws")?.isEnabled == true)
        #expect(try picker(model.t("Flow"), in: host).titleOfSelectedItem == "xtls-rprx-vision")
        #expect(try picker(model.t("Client fingerprint"), in: host).titleOfSelectedItem == "chrome")
        try saveVIS101EditorFrame(host, name: "108-security-action-\(language)")
        try choose("xhttp", on: picker(model.t("Transport"), in: host))
        try await settlePickerFixture(host)
        try saveVIS101EditorFrame(host, name: "107-transport-action-\(language)")
        try choose("stream-up", on: picker(model.t("XHTTP mode"), in: host))
        try await settlePickerFixture(host)
        #expect(try picker(model.t("XHTTP mode"), in: host).titleOfSelectedItem == "stream-up")
        try saveVIS101EditorFrame(host, name: "109-xhttp-action-\(language)")
    }
}

@Test @MainActor func editorNativeGeneratedPickerUpdatesVMessDependentFields() async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    var drafts = ProtocolDrafts(creationDocument: initial)
    _ = try drafts.select(.vmess, current: initial)
    _ = try drafts.set("Server", value: "example.invalid", name: "Fixture")
    let document = try drafts.set("ID", value: "123e4567-e89b-12d3-a456-426614174000", name: "Fixture")
    let fields = GeneratedFieldProbe()
    try await withEditorPickerFixture(model: model, document: document, tab: .upstream,
                                      drafts: drafts, generatedFields: fields) { host in
        try await settlePickerFixture(host) { fields.keys.contains("ServerName") }
        #expect(!fields.keys.contains("VMessPath"))
        #expect(!fields.keys.contains("VMessExtra"))
        try choose("ws", on: picker("Transport", in: host))
        try await settlePickerFixture(host) { fields.keys.contains("VMessPath") }
        #expect(try picker("Transport", in: host).titleOfSelectedItem == "ws")
        #expect(!fields.keys.contains("VMessExtra"))
        try choose("xhttp", on: picker("Transport", in: host))
        try await settlePickerFixture(host) { fields.keys.contains("VMessExtra") }
        #expect(try picker("Transport", in: host).titleOfSelectedItem == "xhttp")
        #expect(fields.keys.contains("VMessPath"))
        try choose("tcp", on: picker("Transport", in: host))
        try await settlePickerFixture(host) {
            fields.keys.contains("ServerName") && fields.keys.isDisjoint(with: ["VMessPath", "VMessExtra"])
        }
        #expect(try picker("Transport", in: host).titleOfSelectedItem == "tcp")
    }
}

@MainActor private final class GeneratedFieldProbe {
    var keys: Set<String> = []
}

@MainActor private func withEditorPickerFixture(
    model: AppModel, document: ConfigDocument, tab: EditorTab, drafts: ProtocolDrafts? = nil,
    generatedFields: GeneratedFieldProbe? = nil,
    run: (NSView) async throws -> Void
) async throws {
    let frame = NSRect(x: 0, y: 0, width: 800, height: 900)
    let host = NSHostingView(rootView: EditorView(model: model, profile: StoredProfile(document: document),
                                                  creating: drafts != nil, initialTab: tab, initialDrafts: drafts)
        .frame(width: frame.width, height: frame.height).environment(\.colorScheme, .light)
        .onPreferenceChange(EditorGeneratedTextFields.self) { keys in
            Task { @MainActor in generatedFields?.keys = keys }
        })
    host.frame = frame
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settlePickerFixture(host)
    #expect(!window.isVisible)
    try await run(host)
}

@MainActor private func settlePickerFixture(_ host: NSView, until ready: () -> Bool = { true }) async throws {
    for _ in 0..<20 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()
        if ready() { return }
    }
    try #require(ready(), "The expected controls did not appear after layout")
}

@MainActor private func picker(_ label: String, in root: NSView) throws -> NSPopUpButton {
    func find(_ view: NSView) -> NSPopUpButton? {
        if let button = view as? NSPopUpButton, button.accessibilityLabel() == label { return button }
        return view.subviews.lazy.compactMap(find).first
    }
    return try #require(find(root), Comment(rawValue: label))
}

@MainActor private func choose(_ title: String, on picker: NSPopUpButton) throws {
    let menu = try #require(picker.menu)
    let item = try #require(menu.item(withTitle: title))
    try #require(item.isEnabled)
    menu.performActionForItem(at: menu.index(of: item))
}

@Test @MainActor func generatedPickerMutationPreservesWrapperThroughSave() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appending(path: "validate.sh")
    try Data("test \"$1\" = validate && test -f \"$2\"\n".utf8).write(to: script)
    let library = ProfileLibrary(directory: root.appending(path: "profiles"))
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("The fixture must not contact the daemon")
        throw DaemonError.unavailable
    }), launch: {
        Issue.record("The fixture must not launch Core")
        throw DaemonError.unavailable
    })
    let model = AppModel(library: library, coreCLI: CoreCLI(testShellScript: script, timeout: .seconds(2)),
                         defaults: settings.defaults, connection: connection)
    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    var drafts = ProtocolDrafts(creationDocument: initial)
    var document = try drafts.select(.vmess, current: initial)
    _ = try EditorView.applyGeneratedField("Server", value: "example.invalid", drafts: &drafts, document: &document)
    _ = try EditorView.applyGeneratedField("ID", value: "123e4567-e89b-12d3-a456-426614174000",
                                           drafts: &drafts, document: &document)
    document.set("AccessKey", "Future", "opaque")
    #expect(try EditorView.applyGeneratedField("VMessNetwork", value: "ws", drafts: &drafts, document: &document))
    let uri = try EditorProtocol.vmess.uri(values: [
        "Server": "example.invalid", "ID": "123e4567-e89b-12d3-a456-426614174000", "VMessNetwork": "ws"
    ])
    #expect(document.accessKey == uri)
    #expect(document.value("AccessKey", "Future") == "opaque")
    #expect(await model.create(document))
    let persisted = try #require((try await library.load()).profiles.first)
    #expect(persisted.document.text == document.text)
}
