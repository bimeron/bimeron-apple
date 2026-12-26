import AppKit
import SwiftUI
import Testing
@testable import BimeronApp

@MainActor
struct ShadowsocksPluginRenderTests {
    @Test(arguments: ["obfs-local", "v2ray-plugin"], ["en", "ru"])
    func renderPluginOptions(plugin: String, language: String) throws {
        let raw = plugin == "obfs-local"
            ? "obfs=http;obfs-host=cover.example.invalid;obfs-uri=/fixture;http-method=GET;future=keep"
            : "mode=websocket;tls;host=cover.example.invalid;path=/fixture;mux=0;future=keep"
        let draft = try #require(ShadowsocksPluginOptions(plugin: plugin, raw: raw))
        let pathKey = plugin == "obfs-local" ? "obfs-uri" : "path"
        let path = try #require(draft.fields.first { $0.key == pathKey })
        let edited = try #require(draft.replacing(path, with: "/edited"))
        #expect(edited == raw.replacingOccurrences(of: "/fixture", with: "/edited"))

        let visibility = PluginOptionsVisibility()
        let content = Form {
            ShadowsocksPluginOptionsView(plugin: plugin, options: .constant(edited), translate: { Localization.text($0, language: language) },
                                         visibility: visibility)
        }.formStyle(.grouped)

        try render(content, name: "\(plugin)-hidden\(language == "en" ? "" : "-ru")")
        visibility.toggle(for: plugin)
        #expect(visibility.isRevealed(for: plugin))
        try render(content, name: "\(plugin)-revealed\(language == "en" ? "" : "-ru")")
        visibility.hide()
        #expect(!visibility.isRevealed(for: plugin))
        try render(content, name: "\(plugin)-closed\(language == "en" ? "" : "-ru")")
    }

    private func render<Content: View>(_ content: Content, name: String) throws {
        let size = NSSize(width: 452, height: 320)
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height)
            .background(.white).environment(\.colorScheme, .light))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        if let output = ProcessInfo.processInfo.environment["BIMERON_A05_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try png.write(to: directory.appending(path: "a05-light-plugin-\(name).png"), options: .atomic)
        }
    }
}
