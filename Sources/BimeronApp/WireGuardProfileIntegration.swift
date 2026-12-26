import BimeronCoreCLI
import BimeronModel
import Foundation
import SwiftUI

extension AppModel {
    private func wireGuardCLI() async throws -> (CoreCLI, WireGuardCLI) {
        guard let runner = validationCLI else { throw WGFailure.unsupported }
        return (runner, try await runner.wireGuard())
    }

    private func saveWireGuard(_ wrapper: ConfigDocument, source: WGDocument, backend: WGCapabilities,
                               runner: CoreCLI, original: StoredProfile? = nil, expected: Data? = nil) async throws {
        let fields = try source.packetFields(for: backend)
        let saved = try await library.saveWireGuard(wrapper, source: Data(source.text.utf8), fields: fields,
                                                     original: original, expectedSource: expected,
                                                     orderWarning: orderWarning) { url in
            do { _ = try await runner.validate(fileURL: url) }
            catch { throw WGFailure.invalidDocument }
        }
        await load(selecting: saved.id)
    }

    func importWireGuard(input: String, name: String) async throws {
        let (runner, cli) = try await wireGuardCLI()
        let source = if AddProfileDraft.wireGuardInput(input) == .link {
            try await cli.importLink(ProfileInput.normalized(input))
        } else {
            try await cli.inspect(input)
        }
        try await saveWireGuard(Self.wireGuardWrapper(name: name.isEmpty ? source.name ?? "" : name),
                                source: source, backend: cli.capabilities, runner: runner)
    }

    func importWireGuard(file: URL, name: String) async throws -> Bool {
        let contents = try WireGuardPair.read(file)
        guard let text = String(data: contents, encoding: .utf8) else { throw ProfileError.invalidUTF8 }
        let wrapper = try ConfigDocument(data: contents)
        if let companion = try WireGuardPair.companion(for: wrapper, beside: file) {
            guard wrapper.isWireGuard else { throw ProfileError.invalid("WireGuard source") }
            let bytes = try WireGuardPair.read(companion)
            let (runner, cli) = try await wireGuardCLI()
            let source = try await cli.inspect(file: bytes)
            try WireGuardPair.validateMaterialized(wrapper, fields: source.packetFields(for: cli.capabilities))
            try await saveWireGuard(wrapper, source: source, backend: cli.capabilities, runner: runner)
            return true
        }
        if wrapper.value("AccessKey", "File") == nil {
            // A standalone explicit wrapper has no editable source to reopen.
            if wrapper.isWireGuard { throw ProfileError.missing("WireGuard source file") }
            if wrapper.value("Profile", "Version") != nil { return false }
        }
        guard let runner = validationCLI, let cli = try? await runner.wireGuard() else { return false }
        let title = name.isEmpty ? file.deletingPathExtension().lastPathComponent : name
        if try await cli.isWireGuard(text) {
            try await saveWireGuard(Self.wireGuardWrapper(name: title), source: cli.inspect(file: contents),
                                    backend: cli.capabilities, runner: runner)
            return true
        }
        guard let linked = try? WireGuardPair.linkedSource(wrapper, beside: file) else { return false }
        let bytes = try WireGuardPair.read(linked)
        guard let linkedText = String(data: bytes, encoding: .utf8),
              (try? await cli.isWireGuard(linkedText)) == true else { return false }
        var named = wrapper
        if named.name.isEmpty { named.set("Profile", "Name", title) }
        try await saveWireGuard(named, source: cli.inspect(file: bytes), backend: cli.capabilities, runner: runner)
        return true
    }

    private static func wireGuardWrapper(name: String) throws -> ConfigDocument {
        var document = try ConfigDocument("[Profile]\nVersion = 1\n\n[Interface]\nMode = vpn\n\n[Routing]\nAllowedIPsMode = only\n")
        document.set("Profile", "Name", name.isEmpty ? "WireGuard" : name)
        return document
    }

    /// The caller can discard this draft without creating a library entry.
    func newWireGuardDraft() async throws -> (profile: StoredProfile, context: EditorView.WireGuardContext) {
        let (runner, cli) = try await wireGuardCLI()
        guard cli.capabilities.supports("") else { throw WGFailure.unsupported }
        let source = try await cli.inspect("")
        guard source.fieldsError == nil, source.fields.isEmpty else { throw WGFailure.invalidResponse }
        var wrapper = try Self.wireGuardWrapper(name: "")
        wrapper.set("AccessKey", "Type", "wireguard")
        let context = EditorView.WireGuardContext(document: source, cli: cli, backend: cli.capabilities) { [self] wrapper, source in
            try await saveWireGuard(wrapper, source: source, backend: cli.capabilities, runner: runner)
        }
        return (StoredProfile(document: wrapper), context)
    }

    func wireGuardContext(for profile: StoredProfile) async throws -> EditorView.WireGuardContext? {
        let file = await library.file(for: profile.id)
        guard let url = try WireGuardPair.companion(for: profile.document, beside: file) else { return nil }
        let bytes = try WireGuardPair.read(url)
        let (runner, cli) = try await wireGuardCLI()
        let document = try await cli.inspect(file: bytes)
        if document.problems.isEmpty, document.fieldsError == nil, cli.capabilities.supports(document.version) {
            let fields = try document.packetFields(for: cli.capabilities)
            guard fields.allSatisfy({ profile.document.value("AccessKey", $0.key) == $0.value }) else {
                throw EditorSaveError.staleOriginal
            }
        }
        return EditorView.WireGuardContext(document: document, cli: cli, backend: cli.capabilities) { [self] wrapper, source in
            try await saveWireGuard(wrapper, source: source, backend: cli.capabilities, runner: runner,
                                    original: profile, expected: bytes)
        }
    }
}

struct WireGuardProfileEditor: View {
    let model: AppModel
    let profile: StoredProfile
    let creating: Bool
    @State private var context: EditorView.WireGuardContext?
    @State private var failed = false

    var body: some View {
        if !profile.document.isWireGuard {
            EditorView(model: model, profile: profile, creating: creating)
        } else if let context {
            EditorView(model: model, profile: profile, wireGuard: context)
        } else if failed {
            Text(model.t("Unable to open the WireGuard source.")).padding()
        } else {
            ProgressView().padding().task {
                do {
                    context = try await model.wireGuardContext(for: profile)
                    failed = context == nil
                } catch { failed = true }
            }
        }
    }
}
