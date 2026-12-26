import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@MainActor func renderA04RemainingFixtures(
    library: ProfileLibrary,
    root: URL,
    render: (String, ConfigDocument, EditorTab, ProtocolDrafts?) throws -> Void
) async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let key = root.appending(path: "key.txt")
    try Data("socks5://example.invalid:1080".utf8).write(to: key)
    let source = root.appending(path: "source.conf")
    let bytes = Data("[Profile]\nVersion = 1\nName = Fixture\n[AccessKey]\nFile = key.txt\n".utf8)
    try bytes.write(to: source)
    let imported = try await library.importFile(source)
    #expect(imported.document.accessProtocol == .socks5)
    #expect(try Data(contentsOf: source) == bytes)
    try render("fixture-file-imported", imported.document, .general, nil)

    let ssh = try ConfigDocument.new(name: "Fixture", key: "ssh://fixture@example.invalid:22")
    try render("fixture-ssh-imported", ssh, .upstream, nil)

    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [
        "Method": "aes-128-gcm", "Plugin": "v2ray-plugin"
    ])
    try render("light-cipher-plugin-selection", initial, .general, ProtocolDrafts(creationDocument: initial))
}

@Test @MainActor func editorRoutesLocalShadowTLSValidationToMissingField() throws {
    var document = try EditorProtocol.ss.document(name: "Fixture", values: ["Server": "example.invalid"])
    document.setShadowTLSEnabled(true)
    for field in ["ServerName", "Password"] {
        do {
            try document.validateLocally()
            Issue.record("Missing ShadowTLS field should block save")
        } catch let problem as ProfileError {
            let expected = "ShadowTLS." + field
            #expect(problem == .missing(expected))
            let destination = try #require(EditorView.validationDestination(for: problem, creating: true))
            #expect(destination.tab == .upstream)
            #expect(destination.field == expected)
        }
        document.setShadowTLSValue(field, "fixture.example.invalid")
    }
    try document.validateLocally()
}

@Test @MainActor func editorTabTitleUsesAcceptedRawProtocolAfterReopening() throws {
    let source = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    let raw = try EditorProtocol.vless.document(name: "Fixture", values: ["Network": "ws", "Security": "tls"])
    var drafts = ProtocolDrafts(creationDocument: source)
    try drafts.acceptRaw(raw, previous: source)
    #expect(drafts.selected == .vless)
    let reopened = try ConfigDocument(raw.text)
    #expect(EditorView.tabTitle(.upstream, access: reopened.accessProtocol, pairedWireGuard: false) == "VLESS")
    let restored = try drafts.select(.ss, current: reopened)
    #expect(restored.text == source.text)
    #expect(EditorView.tabTitle(.upstream, access: restored.accessProtocol, pairedWireGuard: false) == "Protocol")
}

@Test @MainActor func editorKeepsPopulatedInactiveVMessFieldsAcrossTransportChanges() throws {
    var values = ["VMessNetwork": "tcp", "VMessTLS": "tls"]
    func isVisible(_ key: String) -> Bool {
        EditorView.generatedFieldIsVisible(key, variant: .vmess, value: { values[$0] ?? "" })
    }
    #expect(!isVisible("VMessPath"))
    #expect(!isVisible("PublicKey"))
    values["VMessNetwork"] = "xhttp"
    #expect(isVisible("VMessPath"))
    #expect(isVisible("VMessExtra"))
    values["VMessExtra"] = "opaque-fixture"
    values["VMessNetwork"] = "tcp"
    #expect(isVisible("VMessExtra"))
    #expect(values["VMessExtra"] == "opaque-fixture")
}

@Test @MainActor func editorValidationFeedbackExcludesUntrustedFieldNamesAndMessages() {
    let privateText = "untrusted-fixture-value"
    #expect(!EditorView.safeValidationSummary(.duplicate(privateText)).contains(privateText))
    #expect(!EditorView.safeValidationSummary(.invalid(privateText)).contains(privateText))
    #expect(EditorView.safeSaveFailureMessage(privateText, translate: { $0 }) == "Unable to save the profile.")
    #expect(EditorView.safeSaveFailureMessage("Core validation timed out", translate: { $0 }) == "Core validation timed out")
}

@Test @MainActor func decodedVLESSFieldsRequireTheirOwnRevealAndRetainOriginalURI() throws {
    let source = "vless://fixture-id@example.invalid:443?type=ws&security=tls&path=%2Ffixture&extra=opaque"
    let document = try ConfigDocument.new(name: "Fixture", key: source)
    let fields = document.vlessInspection
    for field in ["path", "extra"] {
        let value = try #require(fields.first { $0.0 == field }?.1)
        #expect(EditorView.vlessInspectionValue(field: field, value: value, revealed: false) == "••••••••")
        #expect(EditorView.vlessInspectionValue(field: field, value: value, revealed: true) == value)
    }
    #expect(EditorView.vlessInspectionValue(field: "Server", value: "example.invalid", revealed: false) == "example.invalid")
    #expect(document.accessKey == source)
}

@Test @MainActor func editorFileSelectionAcceptsOriginatingTabAndDiscardsStaleCallbacks() throws {
    let profile = UUID()
    let ssh = try EditorProtocol.ssh.document(name: "Fixture", values: [:])
    let ss = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    func request(_ tab: EditorTab) -> EditorView.FileSelectionRequest {
        .init(profileID: profile, accessProtocol: ssh.accessProtocol, source: ssh.source, tab: tab)
    }

    for tab in [EditorTab.general, .upstream] {
        let issued = request(tab)
        var active: EditorView.FileSelectionRequest? = issued
        #expect(issued.consume(active: &active, profileID: profile, document: ssh, tab: tab))
        #expect(active == nil)
        #expect(!issued.consume(active: &active, profileID: profile, document: ssh, tab: tab))
    }

    let issued = request(.general)
    for (currentProfile, currentDocument, currentTab) in [
        (UUID(), ssh, EditorTab.general), (profile, ss, .general), (profile, ssh, .upstream)
    ] {
        var active: EditorView.FileSelectionRequest? = issued
        #expect(!issued.consume(active: &active, profileID: currentProfile, document: currentDocument, tab: currentTab))
        #expect(active == nil)
    }

    let newer = request(.general)
    var active: EditorView.FileSelectionRequest? = newer
    #expect(!issued.consume(active: &active, profileID: profile, document: ssh, tab: .general))
    #expect(active == newer)
    #expect(newer.consume(active: &active, profileID: profile, document: ssh, tab: .general))
}

@Test @MainActor func vlessTransportFieldsFollowTheFormAndKeepInactiveValues() throws {
    let monitored = ["Flow", "ALPN", "PublicKey", "WSPath", "GRPCServiceName", "XHTTPMode"]
    let cases: [(String, String, Set<String>)] = [
        ("tcp", "tls", ["ALPN"]),
        ("tcp", "reality", ["Flow", "PublicKey"]),
        ("grpc", "reality", ["ALPN", "PublicKey", "GRPCServiceName"]),
        ("xhttp", "reality", ["ALPN", "PublicKey", "XHTTPMode"])
    ]
    for (transport, security, expected) in cases {
        let document = try EditorProtocol.vless.document(name: "Fixture", values: [
            "Network": transport, "Security": security
        ])
        #expect(Set(monitored.filter { EditorView.protocolFieldIsVisible($0, in: document) }) == expected)
        #expect(EditorView.canAddShadowTLS(to: document))
    }
    var document = try EditorProtocol.vless.document(name: "Fixture", values: [
        "Network": "tcp", "Security": "reality", "Flow": "xtls-rprx-vision"
    ])
    document.setShadowTLSEnabled(true)
    document.setShadowTLSValue("Password", "fixture-only")
    document.set("AccessKey", "Network", "ws")
    #expect(ProtocolDrafts.compatibilityIssue(for: document) != nil)
    #expect(!EditorView.canAddShadowTLS(to: document))
    #expect(EditorView.protocolFieldIsVisible("Flow", in: document))
    #expect(document.value("AccessKey", "Flow") == "xtls-rprx-vision")
    #expect(document.shadowTLSEnabled)
    #expect(document.shadowTLSValue("Password") == "fixture-only")
    document.set("AccessKey", "Network", "tcp")
    #expect(EditorView.canAddShadowTLS(to: document))
}
