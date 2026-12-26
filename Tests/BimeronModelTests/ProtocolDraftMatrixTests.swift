import BimeronModel
import Foundation
import Testing

@Test func blankManualShadowsocksDraftUsesCreationDefaults() throws {
    let document = try EditorProtocol.ss.document(name: "", values: [:])
    #expect(document.name.isEmpty)
    #expect(document.value("AccessKey", "Server") == nil)
    #expect(document.value("AccessKey", "Password") == nil)
    #expect(document.value("AccessKey", "Port") == "8388")
    #expect(document.value("AccessKey", "Method") == "aes-128-gcm")
    #expect(document.mode == "vpn")
}

@Test func shadowsocksFormPortReflectsRawRemoval() throws {
    let original = try EditorProtocol.ss.document(name: "", values: [:])
    var drafts = ProtocolDrafts(creationDocument: original)
    #expect(drafts.portValue(in: original, showingDefault: true) == "8388")
    var edited = original
    edited.remove("AccessKey", "Port")
    let raw = try ConfigDocument(edited.text)
    try drafts.acceptRaw(raw, previous: original)
    #expect(drafts.portValue(in: raw, showingDefault: true).isEmpty)
    #expect(raw.value("AccessKey", "Port") == nil)
}

@Test func shadowsocksPortStepperChangesOnlyAnExistingInRangePort() throws {
    let original = try EditorProtocol.ss.document(name: "", values: [:])
    var drafts = ProtocolDrafts(creationDocument: original)
    let incremented = drafts.stepPort(by: 1, in: original)
    #expect(incremented.value("AccessKey", "Port") == "8389")
    #expect(drafts.stepPort(by: -1, in: incremented).value("AccessKey", "Port") == "8388")
    let upperBound = drafts.setPort("65535", in: original)
    #expect(drafts.stepPort(by: 1, in: upperBound).text == upperBound.text)
    let lowerBound = drafts.setPort("1", in: original)
    #expect(drafts.stepPort(by: -1, in: lowerBound).text == lowerBound.text)
    var raw = original
    raw.remove("AccessKey", "Port")
    try drafts.acceptRaw(raw, previous: original)
    #expect(drafts.stepPort(by: 1, in: raw).text == raw.text)
}

@Test(arguments: EditorProtocol.allCases)
func protocolDraftSwitchingPreservesEveryVariantBytes(_ variant: EditorProtocol) throws {
    var drafts = ProtocolDrafts()
    var current = try drafts.select(variant, current: EditorProtocol.ss.document(name: "Draft", values: [:]))
    let values = ["Server": "draft.example", "Port": "9443", "Password": "private:@/?# %value",
                  "Username": "draft-user", "ID": "123e4567-e89b-12d3-a456-426614174000"]
    if variant.generated {
        for key in variant.fields {
            if let value = values[key] { current = try drafts.set(key, value: value, name: "Draft") }
        }
    } else {
        for (key, value) in values { current.set("AccessKey", key, value) }
    }
    let source = "\u{FEFF}" + current.text
        .replacingOccurrences(of: "[AccessKey]\n", with: "[AccessKey]\n; retain protocol extensions\nFuture = opaque%2fvalue\n")
        .replacingOccurrences(of: "\n", with: "\r\n") + "# mixed ending\n# no final newline"
    current = try ConfigDocument(source)
    let bytes = Data(source.utf8)

    for other in EditorProtocol.allCases where other != variant {
        let inactive = try drafts.select(other, current: current)
        current = try drafts.select(variant, current: inactive)
        #expect(Data(current.text.utf8) == bytes)
        #expect(drafts.selected == variant)
        if variant.generated {
            for key in variant.fields {
                if let value = values[key] { #expect(drafts.value(key) == value) }
            }
            try drafts.checkParameterSource(current)
        }
    }
}

@Test(arguments: EditorProtocol.allCases.filter(\.generated))
func everyGeneratedDraftKeepsChangedRawLinkAuthoritative(_ variant: EditorProtocol) throws {
    var drafts = ProtocolDrafts()
    _ = try drafts.select(variant, current: EditorProtocol.ss.document(name: "Draft", values: [:]))
    let generated = try drafts.set("Server", value: "form.example", name: "Draft")
    let rawLink = try variant.uri(values: ["Server": "raw.example", "Password": "raw-secret"])
    let source = "\u{FEFF}" + generated.text.replacingOccurrences(of: "\n", with: "\r\n")
        .replacingOccurrences(of: generated.accessKey, with: rawLink) + "# retained EOF"
    let raw = try ConfigDocument(source)

    try drafts.checkSave(raw, raw: true)
    #expect(throws: ProfileError.invalid("GeneratedAccessKey")) { try drafts.checkSave(raw, raw: false) }
    #expect(throws: ProfileError.invalid("GeneratedAccessKey")) { try drafts.select(.ss, current: raw) }
    #expect(drafts.selected == variant)
    #expect(drafts.value("Server") == "form.example")
    #expect(Data(raw.text.utf8) == Data(source.utf8))

    let restored = try drafts.restoringGeneratedSource(in: raw)
    #expect(Data(restored.text.utf8) == Data(source.replacingOccurrences(of: rawLink, with: generated.accessKey).utf8))
    try drafts.checkSave(restored, raw: false)
}

@Test(arguments: EditorProtocol.allCases)
func reopenAfterWindowsAndMacRename(_ variant: EditorProtocol) throws {
    let created = try variant.document(name: "Original", values: [
        "Server": "fixture.example", "Password": "fixture%20secret",
        "Username": "fixture", "ID": "123e4567-e89b-12d3-a456-426614174000"
    ])
    for newline in ["\r\n", "\n"] {
        let source = "\u{FEFF}" + created.text.replacingOccurrences(of: "\n", with: newline)
            + "; extension" + newline + "Future = opaque%2Fvalue"
        var document = try ConfigDocument(data: Data(source.utf8))
        try document.validateLocally()
        document.set("Profile", "Name", "Renamed")
        let reopened = try ConfigDocument(data: Data(document.text.utf8))
        try reopened.validateLocally()
        #expect(Data(reopened.text.utf8) == Data(source.replacingOccurrences(of: "Original", with: "Renamed").utf8))
        #expect(reopened.accessProtocol == created.accessProtocol)
    }
}

@Test func rawTypeSwitchKeepsNewPortAndRejectsConflictingSources() throws {
    var drafts = ProtocolDrafts()
    let previous = try EditorProtocol.ss.document(name: "Test", values: [:])
    var changed = try EditorProtocol.socks5.document(name: "Test", values: ["Server": "proxy.example"])
    try drafts.acceptRaw(changed, previous: previous)
    #expect(drafts.selected == .socks5)
    #expect(drafts.portValue(in: changed) == "1080")
    changed.set("AccessKey", "Key", "ss://fixture")
    #expect(changed.formEditingIssue != nil)
    #expect(throws: ProfileError.invalid("AccessKey")) { try drafts.acceptRaw(changed, previous: previous) }
    #expect(drafts.selected == .socks5)
    #expect(try ConfigDocument("[Profile]\r\n; comment\r\nbroken").syntaxErrorLine == 3)
}

@Test(arguments: ["hysteria2", "tuic", "anytls", "vmess", "naive"])
func desktopExplicitProfilesStayExplicit(_ type: String) throws {
    let extra = type == "naive" ? "Network = quic" : "ServerName = server.example"
    let source = "[Profile]\r\nVersion = 1\r\nName = Fixture\r\n[AccessKey]\r\nType = \(type)\r\nServer = host.example\r\nPort = 443\r\n\(extra)\r\n"
    var document = try ConfigDocument(source)
    try document.validateLocally()
    #expect(document.accessProtocol != nil)
    #expect(document.formEditingIssue == nil)
    if type == "naive" { #expect(document.shadowTLSCompatibilityIssue != nil) }
    document.set("AccessKey", "Server", "new.example")
    #expect(document.text == source.replacingOccurrences(of: "host.example", with: "new.example"))
}

@Test(arguments: AccessProtocol.allCases)
func legacySourceAliasesSurviveRename(_ family: AccessProtocol) throws {
    for scheme in family.schemes {
        let uri = "\(scheme)://fixture.example?future=%2f%2F#label"
        for key in ["Key", family.rawValue] {
            let source = "[Profile]\r\nVersion = 1\r\nName = Before\r\n[AccessKey]\r\n\(key) = \(uri)"
            var document = try ConfigDocument(source)
            #expect(document.accessProtocol == family)
            #expect(document.formEditingIssue == nil)
            document.set("Profile", "Name", "After")
            #expect(Data(document.text.utf8) == Data(source.replacingOccurrences(of: "Before", with: "After").utf8))
        }
    }
}

@Test func desktopMixedSourceRequiresRaw() throws {
    let source = "[Profile]\nVersion = 1\nName = Mixed\n[AccessKey]\nSS = ss://aes-256-gcm:fixture@example.invalid:443\nPlugin = v2ray-plugin\n"
    let document = try ConfigDocument(source)
    #expect(document.formEditingIssue != nil)
    #expect(document.text == source)
}

@Test func rawCannotReplaceAnOccupiedProtocolDraft() throws {
    var drafts = ProtocolDrafts()
    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    var saved = try drafts.select(.socks5, current: initial)
    saved.set("AccessKey", "Password", "saved-fixture")
    let previous = try drafts.select(.ss, current: saved)
    var raw = saved
    raw.set("AccessKey", "Password", "raw-fixture")
    #expect(throws: ProfileError.invalid("AccessKey")) { try drafts.acceptRaw(raw, previous: previous) }
    #expect(drafts.selected == .ss)
    #expect(raw.value("AccessKey", "Password") == "raw-fixture")
    // Cancel the Raw replacement by restoring its input, then select the saved draft.
    try drafts.acceptRaw(previous, previous: previous)
    let restored = try drafts.select(.socks5, current: previous)
    #expect(restored.text == saved.text)
}

@Test func explicitNaiveQUICDoesNotAcquireH2Draft() throws {
    var drafts = ProtocolDrafts()
    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    let h2 = try drafts.select(.naiveH2, current: initial)
    var raw = h2
    raw.set("AccessKey", "Network", "quic")
    #expect(throws: ProfileError.invalid("AccessKey")) { try drafts.acceptRaw(raw, previous: h2) }
    #expect(drafts.selected == .naiveH2)
    #expect(raw.value("AccessKey", "Network") == "quic")
    try drafts.acceptRaw(h2, previous: h2)
    let other = try drafts.select(.ss, current: h2)
    #expect(try drafts.select(.naiveH2, current: other).text == h2.text)
}

@Test func pairedRawAccessKeyCannotBeOverwrittenByStagedWireGuardFields() throws {
    let source = "\u{FEFF}[Profile]\r\nName = Fixture\r\n[ AccessKey ]\r\nType = wireguard\r\nEndpoint = old.example:443\r\nFuture = opaque\r\n[Routing]\r\nDefault = proxy"
    let original = try ConfigDocument(source)
    let renamed = try ConfigDocument(source.replacingOccurrences(of: "Fixture", with: "Renamed"))
    try ProtocolDrafts.checkPairedAccessKey(renamed, original: original)
    for edit in [
        source.replacingOccurrences(of: "old.example", with: "new.example"),
        source.replacingOccurrences(of: "Future = opaque", with: "Future = edited"),
        source.replacingOccurrences(of: "Type = wireguard", with: "Key = ss://fixture"),
        source + "\r\n[AccessKey]\r\nKey = ss://fixture",
        "[Profile]\nName = Fixture"
    ] {
        let raw = try ConfigDocument(edit)
        #expect(throws: ProfileError.invalid("PairedAccessKey")) {
            try ProtocolDrafts.checkPairedAccessKey(raw, original: original)
        }
        #expect(raw.text == edit)
    }
}

@Test func pairedWireGuardRuleAdditionPassesSaveGuard() throws {
    let source = try ConfigDocument("[Profile]\nVersion = 1\nName = Fixture\n")
    let id = UUID()
    let fields = ["Type": "wireguard", "Endpoint": "old.example:443"]
    let persisted = try WireGuardPair.materialize(source, fields: fields, source: id)
    var draft = try ConfigDocument(persisted.text)
    draft.addRule()
    try ProtocolDrafts.checkPairedAccessKey(draft, original: persisted)
    let saved = try WireGuardPair.materialize(draft, fields: fields, source: id)
    #expect(saved.rules == draft.rules)
    #expect(saved.value("AccessKey", "Endpoint") == "old.example:443")

    draft.set("AccessKey", "Endpoint", "new.example:443")
    #expect(throws: ProfileError.invalid("PairedAccessKey")) {
        try ProtocolDrafts.checkPairedAccessKey(draft, original: persisted)
    }
}

@Test func vlessWebSocketRealityExplainsCoreRestriction() throws {
    var document = try EditorProtocol.vless.document(name: "Fixture", values: [
        "Server": "fixture.example", "Network": "ws", "Security": "reality"
    ])
    let raw = document.text
    #expect(document.editorCompatibilityIssue != nil)
    #expect(ProtocolDrafts.compatibilityIssue(for: document) ==
            "Core requires TLS for VLESS over WebSocket. Select TLS or change the transport to use REALITY.")
    #expect(throws: ProfileError.invalid("VLESS.WebSocketSecurity")) {
        try ConfigDocument(raw).validateLocally()
    }
    #expect(document.text == raw)
    document.set("AccessKey", "Security", "tls")
    #expect(ProtocolDrafts.compatibilityIssue(for: document) == nil)
    try document.validateLocally()
    document.set("AccessKey", "Network", "grpc")
    document.set("AccessKey", "Security", "reality")
    #expect(ProtocolDrafts.compatibilityIssue(for: document) == nil)
}

@Test(arguments: ["0", "8192", "-1", "8193", "text"])
func vlessWebSocketEarlyDataMatchesCoreRange(_ value: String) throws {
    let document = try EditorProtocol.vless.document(name: "Fixture", values: [
        "Server": "fixture.example", "Network": "ws", "Security": "tls",
        "WSPath": "/fixture", "WSHost": "fixture.example", "WSEarlyData": value
    ])
    if value == "0" || value == "8192" {
        try ConfigDocument(document.text).validateLocally()
    } else {
        #expect(throws: ProfileError.invalid("WSEarlyData")) { try document.validateLocally() }
    }
}
