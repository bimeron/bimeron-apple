import AppKit
import BimeronSSHAuth
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@MainActor
struct A05RenderTests {
    @Test(arguments: ["keyboard_interactive", "password"], ["en", "ru"])
    func renderA05SSHLightFixture(kind: String, language: String) throws {
        let interactive = kind == "keyboard_interactive"
        let challenge = try SSHAuthChallenge(id: fixtureID, kind: kind,
                                             prompts: interactive ? ["User name", "One-time code"] : ["Password"],
                                             echo: interactive ? [true, false] : [false])
        var state = try observe(.ssh(challenge))
        let candidate = try state.requestForPresentation(guiAvailable: true, now: .now)
        let request = try #require(candidate)
        let sheet = SSHAuthRequestView(request: request, language: language, submit: { _, _ in
            Issue.record("Rendering must not submit answers")
        }, finish: { _, _ in })
        try render(sheet, name: (interactive ? "115-ssh-interactive" : "116-ssh-password") + (language == "en" ? "" : "-ru"),
                   height: interactive ? 184 : 144)
    }

    @Test(arguments: ["en", "ru"])
    func renderA05SSConfLightFixture(language: String) throws {
        let redirect = try SSConfRedirect(id: fixtureID, from: "https://source.example.invalid",
                                          to: "https://target.example.invalid")
        let state = try observe(.redirect(redirect))
        let request = try #require(state.redirectRequest)
        let sheet = SSConfRequestView(request: request, language: language) { _, approved in
            if approved { Issue.record("Rendering must not approve a redirect") }
        }
        try render(sheet, name: "75-ssconf-consent" + (language == "en" ? "" : "-ru"), height: 224)
    }

    private let fixtureID = String(repeating: "a", count: 32)

    private func observe(_ prompt: ProviderPrompt) throws -> SSHAuthState {
        let scope = try SSHAuthScope(attempt: UUID(), instance: "visual-fixture", session: "one")
        let now = Date.now
        var state = SSHAuthState(scope: scope)
        try state.observeProvider(prompt, responseScope: scope, currentScope: scope,
                                  remainingMS: 120_000, pollStarted: now, now: now, guiAvailable: true)
        return state
    }

    private func render<Content: View>(_ content: Content, name: String, height: CGFloat) throws {
        let size = NSSize(width: 452, height: height)
        let host = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height)
            .background(.white)
            .environment(\.colorScheme, .light))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        if let output = ProcessInfo.processInfo.environment["BIMERON_A05_RENDER_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try data.write(to: directory.appending(path: "a05-light-\(name).png"), options: .atomic)
        }
    }
}
