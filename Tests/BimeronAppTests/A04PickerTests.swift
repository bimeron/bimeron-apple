import BimeronModel
import Testing
@testable import BimeronApp

@Test @MainActor func creationPickerRestoresDraftAndRejectsReplacingChangedRawLink() throws {
    #expect(EditorView.creationPickerChoices == EditorProtocol.allCases)
    let original = try EditorProtocol.ss.document(name: "Fixture", values: [
        "Method": "aes-128-gcm", "Plugin": "v2ray-plugin", "PluginOpts": "path=/fixture;unknown=retain"
    ])
    var drafts = ProtocolDrafts(creationDocument: original)
    let generated = try EditorView.selectCreationProtocol(.hysteria2, current: original, drafts: &drafts)
    var raw = generated
    raw.set("AccessKey", generated.source, "hy2://fixture@example.invalid:443")
    #expect(throws: ProfileError.invalid("GeneratedAccessKey")) {
        try EditorView.selectCreationProtocol(.ss, current: raw, drafts: &drafts)
    }
    #expect(drafts.selected == .hysteria2)
    #expect(raw.accessKey == "hy2://fixture@example.invalid:443")
    let restored = try EditorView.selectCreationProtocol(.ss, current: generated, drafts: &drafts)
    #expect(restored.text == original.text)
}

@Test @MainActor func protocolPickerRejectsWebSocketRealityWithoutDiscardingSettings() throws {
    let source = try EditorProtocol.vless.document(name: "Fixture", values: [
        "Network": "tcp", "Security": "reality", "Flow": "xtls-rprx-vision", "Future": "opaque"
    ])
    let fields = ProtocolField.fields(for: .vless)
    let network = try #require(fields.first { $0.id == "Network" })
    let security = try #require(fields.first { $0.id == "Security" })
    let flow = try #require(fields.first { $0.id == "Flow" })
    let fingerprint = try #require(fields.first { $0.id == "Fingerprint" })
    let xhttp = try #require(fields.first { $0.id == "XHTTPMode" })
    var draft = source
    #expect(!EditorView.applyProtocolPickerChoice("ws", field: network, to: &draft))
    #expect(draft.text == source.text)
    #expect(EditorView.applyProtocolPickerChoice("tls", field: security, to: &draft))
    #expect(EditorView.applyProtocolPickerChoice("ws", field: network, to: &draft))
    #expect(!EditorView.applyProtocolPickerChoice("reality", field: security, to: &draft))
    #expect(draft.value("AccessKey", "Security") == "tls")
    #expect(draft.value("AccessKey", "Flow") == "xtls-rprx-vision")
    #expect(EditorView.applyProtocolPickerChoice("", field: flow, to: &draft))
    #expect(EditorView.applyProtocolPickerChoice("chrome", field: fingerprint, to: &draft))
    #expect(EditorView.applyProtocolPickerChoice("xhttp", field: network, to: &draft))
    #expect(EditorView.applyProtocolPickerChoice("stream-up", field: xhttp, to: &draft))
    #expect(draft.value("AccessKey", "XHTTPMode") == "stream-up")
    #expect(draft.value("AccessKey", "Future") == "opaque")
}

@Test @MainActor func shadowsocksPickerKeepsOptionsWhenPluginIsClearedAndRestored() throws {
    var draft = try EditorProtocol.ss.document(name: "Fixture", values: [
        "Plugin": "obfs-local", "PluginOpts": "obfs=http;unknown=retain"
    ])
    let fields = ProtocolField.fields(for: .shadowsocks)
    let method = try #require(fields.first { $0.id == "Method" })
    let plugin = try #require(fields.first { $0.id == "Plugin" })
    #expect(EditorView.applyProtocolPickerChoice("aes-128-gcm", field: method, to: &draft))
    #expect(!EditorView.applyProtocolPickerChoice("unlisted", field: method, to: &draft))
    #expect(EditorView.applyProtocolPickerChoice("", field: plugin, to: &draft))
    #expect(EditorView.applyProtocolPickerChoice("obfs-local", field: plugin, to: &draft))
    #expect(draft.value("AccessKey", "Method") == "aes-128-gcm")
    #expect(draft.value("AccessKey", "PluginOpts") == "obfs=http;unknown=retain")
}
