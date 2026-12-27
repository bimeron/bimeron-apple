import Testing
@testable import BimeronApp

struct ShadowsocksPluginOptionsTests {
    @Test func editingObfsHostPreservesUnknownOptionsAndOriginalDraft() throws {
        let original = "obfs=http;future=a=b;;obfs-host=old.example"
        let draft = try #require(ShadowsocksPluginOptions(plugin: "obfs-local", raw: original))
        let host = try #require(draft.fields.first { $0.key == "obfs-host" })
        #expect(draft.replacing(host, with: "new.example") == "obfs=http;future=a=b;;obfs-host=new.example")
        #expect(draft.value(for: host) == "old.example")
        #expect(draft.replacing(host, with: "new.example;obfs=tls") == nil)
    }

    @Test func v2rayTLSUsesPresenceAndPreservesMuxZero() throws {
        let draft = try #require(ShadowsocksPluginOptions(plugin: "v2ray-plugin", raw: "tls=false;mux=0;path=/p"))
        let tls = try #require(draft.fields.first { $0.key == "tls" })
        #expect(draft.value(for: tls) != nil)
        #expect(draft.replacing(tls, with: nil) == "mux=0;path=/p")
        #expect(draft.replacing(tls, with: "") == "tls;mux=0;path=/p")
    }

    @Test func ambiguousOrUnknownOptionsStayInRawEditor() {
        #expect(ShadowsocksPluginOptions(plugin: "external", raw: "tls") == nil)
        #expect(ShadowsocksPluginOptions(plugin: "obfs-local", raw: "obfs=tls;obfs=http") == nil)
        #expect(ShadowsocksPluginOptions(plugin: "v2ray-plugin", raw: "mode=quic") == nil)
        #expect(ShadowsocksPluginOptions(plugin: "v2ray-plugin", raw: "path=/a\\;b") == nil)
    }
}

extension ShadowsocksPluginOptionsTests {
    @Test(arguments: ["obfs-local", "v2ray-plugin", "external"])
    @MainActor func pluginValuesRequireExplicitReveal(plugin: String) {
        let visibility = PluginOptionsVisibility()
        #expect(!visibility.isRevealed(for: plugin))
        visibility.toggle(for: plugin)
        #expect(visibility.isRevealed(for: plugin))
        #expect(!visibility.isRevealed(for: "different-plugin"))
        visibility.toggle(for: plugin)
        #expect(!visibility.isRevealed(for: plugin))
        visibility.toggle(for: plugin)
        visibility.hide() // The view calls this when the editor closes.
        #expect(!visibility.isRevealed(for: plugin))
    }
}
