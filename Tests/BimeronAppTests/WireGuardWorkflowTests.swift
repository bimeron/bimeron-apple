import AppKit
import BimeronDaemon
import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp
@testable import BimeronCoreCLI

/// Runs the app's import, edit exchange, save callback and reopen against a
/// subprocess fixture. It does not drive SwiftUI buttons or start a tunnel.
@Test(arguments: ["file", "linked", "empty"]) @MainActor
func wireGuardImportFormRawSaveAndReopen(entry: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let original = "# Original\r\n[Interface]\r\nPrivateKey = synthetic-private\r\nAddress = 192.0.2.2/32\r\n[Peer]\r\nPublicKey = synthetic-peer\r\nEndpoint = 192.0.2.1:51820\r\nAllowedIPs = 192.0.2.0/24\r\n"
    let form = original.replacingOccurrences(of: ":51820", with: ":51821")
    let raw = "# Raw edit\r\n" + form
    let invalid = raw.replacingOccurrences(of: "192.0.2.0/24", with: "invalid")
    let input = root.appending(path: "source.conf")
    let wrapperBytes = Data("[Profile]\nVersion = 1\nName = Fixture\n[AccessKey]\nFile = source.wg\n".utf8)
    let linked = root.appending(path: "source.wg")
    if entry == "linked" {
        try wrapperBytes.write(to: input)
        try Data(original.utf8).write(to: linked)
    } else {
        try Data(original.utf8).write(to: input)
    }

    func inspection(port: Int, text: String? = nil, invalid: Bool = false) throws -> String {
        var reply: [String: Any] = [
            "version": 1, "format": "wireguard", "awg_version": "",
            "allowed_ips": ["ipv4": "partial", "ipv6": "none", "coverage": "partial"],
            "fields": ["Interface/PrivateKey": "synthetic-private", "Interface/Address": "192.0.2.2/32",
                       "Peer/PublicKey": "synthetic-peer", "Peer/Endpoint": "192.0.2.1:\(port)",
                       "Peer/AllowedIPs": invalid ? "invalid" : "192.0.2.0/24"],
            "problems": invalid ? [["code": "wireguard_allowed_ips_invalid", "section": "Peer", "field": "AllowedIPs"]] : []
        ]
        if let text { reply["text"] = text }
        return String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
    }

    let script = root.appending(path: "fixture-core")
    try """
    if [ "$1" = validate ]; then test -f "$2"; exit $?; fi
    [ "$1" = wireguard ] || exit 1
    request=$(/bin/cat)
    case "$request" in
      *'"op":"capabilities"'*) printf '%s\\n' '{"version":1,"capabilities":{"supported":true,"document_api":1,"protocols":["wireguard"]}}' ;;
      *'"op":"detect"'*'File = source.wg'*|*'File = source.wg'*'"op":"detect"'*) printf '%s\\n' '{"version":1,"format":"bimeron"}' ;;
      *'"op":"detect"'*) printf '%s\\n' '{"version":1,"format":"wireguard"}' ;;
      *'"op":"edit"'*'"192.0.2.1:51821"'*|*'"192.0.2.1:51821"'*'"op":"edit"'*) printf '%s\\n' '\(try inspection(port: 51821, text: form))' ;;
      *'"op":"inspect"'*'"text":""'*|*'"text":""'*'"op":"inspect"'*) printf '%s\\n' '{"version":1,"format":"wireguard","awg_version":"","problems":[{"code":"value_required","section":"Interface"}],"allowed_ips":{"ipv4":"none","ipv6":"none","coverage":"partial"}}' ;;
      *'"op":"inspect"'*invalid*|*invalid*'"op":"inspect"'*) printf '%s\\n' '\(try inspection(port: 51821, invalid: true))' ;;
      *'"op":"inspect"'*51821*|*51821*'"op":"inspect"'*) printf '%s\\n' '\(try inspection(port: 51821))' ;;
      *'"op":"inspect"'*51820*|*51820*'"op":"inspect"'*) printf '%s\\n' '\(try inspection(port: 51820))' ;;
      *) exit 1 ;;
    esac
    """.write(to: script, atomically: true, encoding: .utf8)

    let library = ProfileLibrary(directory: root.appending(path: "library"))
    let settings = try IsolatedAppSettings()
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("WireGuard import and editing must not contact the daemon")
        throw DaemonError.invalidProtocol
    }), launch: {
        Issue.record("WireGuard import and editing must not launch Core")
        throw DaemonError.invalidProtocol
    })
    let model = AppModel(library: library,
                         coreCLI: CoreCLI(testShellScript: script, timeout: .seconds(3)),
                         defaults: settings.defaults, connection: connection)
    let imported: StoredProfile
    let context: EditorView.WireGuardContext
    if entry == "empty" {
        // Dropping the context is the cancel path. Neither draft has touched the library.
        _ = try await model.newWireGuardDraft()
        let draft = try await model.newWireGuardDraft()
        imported = draft.profile
        context = draft.context
        #expect(context.document.text.isEmpty)
        #expect(context.document.fields.isEmpty)
        #expect(imported.document.formEditingIssue == nil)
        let rawWrapper = try ConfigDocument(imported.document.text)
        var drafts = ProtocolDrafts(creationDocument: imported.document)
        try EditorView.acceptRawAccessKey(rawWrapper, previous: imported.document,
                                          pairedOriginal: imported.document, creating: true, drafts: &drafts)
        var replacedKey = rawWrapper
        replacedKey.set("AccessKey", "Type", "socks5")
        #expect(throws: ProfileError.invalid("PairedAccessKey")) {
            try EditorView.acceptRawAccessKey(replacedKey, previous: rawWrapper,
                                              pairedOriginal: imported.document, creating: true, drafts: &drafts)
        }
        let storage = root.appending(path: "library")
        #expect(!FileManager.default.fileExists(atPath: storage.path))
        try renderWireGuardWorkflow(context, filename: "a08-light-empty-form.png")
        #expect(!FileManager.default.fileExists(atPath: storage.path))
    } else {
        #expect(await model.addInput(name: "", input: input.absoluteString))
        imported = try #require(model.profiles.first)
        let loadedContext = try await model.wireGuardContext(for: imported)
        context = try #require(loadedContext)
        #expect(context.document.text == original)
    }

    var fields = context.document.fields
    if entry == "empty" {
        fields = ["Interface/PrivateKey": "synthetic-private", "Interface/Address": "192.0.2.2/32",
                  "Peer/PublicKey": "synthetic-peer", "Peer/AllowedIPs": "192.0.2.0/24"]
    }
    fields["Peer/Endpoint"] = "192.0.2.1:51821"
    let edited = try await WireGuardEditor.updateForm(context.document, fields: fields,
                                                     reserved: ["", "", ""], cli: context.cli)
    #expect(edited.text == form)
    let rejected = try await context.cli.inspect(invalid)
    await #expect(throws: WGFailure.self) { try await context.save(imported.document, rejected) }
    #expect(try await library.load().profiles == (entry == "empty" ? [] : [imported]))

    let fromRaw = try await context.cli.inspect(raw)
    try await context.save(imported.document, fromRaw)
    let stored = try #require(model.profiles.first)
    if entry != "empty" { #expect(stored.id == imported.id) }
    let loadedAgain = try await model.wireGuardContext(for: stored)
    let reopened = try #require(loadedAgain)
    #expect(Data(reopened.document.text.utf8) == Data(raw.utf8))
    #expect(reopened.document.fields["Peer/Endpoint"] == "192.0.2.1:51821")
    #expect(try Data(contentsOf: input) == (entry == "linked" ? wrapperBytes : Data(original.utf8)))
    if entry == "linked" { #expect(try Data(contentsOf: linked) == Data(original.utf8)) }

    if entry == "linked" {
        let savedURL = await library.file(for: stored.id)
        let savedCompanion = try WireGuardPair.companion(for: stored.document, beside: savedURL)
        let companion = try #require(savedCompanion)
        #expect(companion != linked)
        #expect(try WireGuardPair.read(companion) == Data(raw.utf8))
        try renderWireGuardWorkflow(reopened, filename: "a08-light-linked-reopened.png")
    } else if entry == "file" {
        try renderWireGuardWorkflow(reopened, filename: "a08-light-reopened.png")
    }
}

@MainActor
private func renderWireGuardWorkflow(_ context: EditorView.WireGuardContext, filename: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A08_RENDER_DIR"] else { return }
    let size = NSSize(width: 720, height: 1000)
    let view = WireGuardEditor(document: context.document, cli: context.cli, backend: context.backend) { _ in
        Issue.record("Rendering must not save")
    }
    .padding(16)
    .frame(width: size.width, height: size.height)
    .background(.white)
    .environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: .aqua)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(bitmap.pixelsWide >= Int(size.width))
    #expect(bitmap.pixelsHigh >= Int(size.height))
    try png.write(to: URL(fileURLWithPath: output).appending(path: filename), options: .atomic)
}
