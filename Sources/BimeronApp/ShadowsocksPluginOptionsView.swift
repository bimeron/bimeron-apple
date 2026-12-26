import SwiftUI

struct ShadowsocksPluginOptionsView: View {
    let plugin: String
    @Binding var options: String
    let translate: (String) -> String

    @State private var visibility: PluginOptionsVisibility

    init(plugin: String, options: Binding<String>, translate: @escaping (String) -> String,
         visibility: PluginOptionsVisibility = PluginOptionsVisibility()) {
        self.plugin = plugin
        _options = options
        self.translate = translate
        _visibility = State(initialValue: visibility)
    }

    var body: some View {
        let revealed = visibility.isRevealed(for: plugin)
        Group {
            Button(translate(revealed ? "Hide plugin options" : "Show plugin options")) {
                visibility.toggle(for: plugin)
            }
            if revealed { optionFields }
        }
            .onChange(of: plugin) { _, _ in visibility.hide() }
            .onDisappear { visibility.hide() }
    }

    @ViewBuilder private var optionFields: some View {
        if let draft = ShadowsocksPluginOptions(plugin: plugin, raw: options) {
            ForEach(draft.fields) { field in
                if field.key == "tls" {
                    Toggle(translate(field.title), isOn: Binding(
                        get: { draft.value(for: field) != nil },
                        set: { update(field, $0 ? "" : nil) }
                    ))
                } else if let choices = field.choices {
                    Picker(translate(field.title), selection: binding(field)) {
                        Text(translate("Use default")).tag("")
                        ForEach(choices, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                } else {
                    TextField(translate(field.title), text: binding(field))
                }
            }
        } else {
            SecureField(translate("Plugin options"), text: $options)
        }
    }

    private func binding(_ field: ShadowsocksPluginOptions.Field) -> Binding<String> {
        Binding(
            get: { ShadowsocksPluginOptions(plugin: plugin, raw: options)?.value(for: field) ?? "" },
            set: { update(field, $0.isEmpty ? nil : $0) }
        )
    }

    private func update(_ field: ShadowsocksPluginOptions.Field, _ value: String?) {
        guard let draft = ShadowsocksPluginOptions(plugin: plugin, raw: options),
              let updated = draft.replacing(field, with: value) else { return }
        options = updated
    }
}

@MainActor @Observable
final class PluginOptionsVisibility {
    private var revealedPlugin: String?

    func isRevealed(for plugin: String) -> Bool { revealedPlugin == plugin }

    func toggle(for plugin: String) { revealedPlugin = isRevealed(for: plugin) ? nil : plugin }
    func hide() { revealedPlugin = nil }
}

struct ShadowsocksPluginOptions {
    struct Field: Identifiable {
        let key: String
        let title: String
        var choices: [String]? = nil
        var id: String { key }
    }

    let fields: [Field]
    private let tokens: [String]

    init?(plugin: String, raw: String) {
        switch plugin {
        case "obfs-local":
            fields = [
                Field(key: "obfs", title: "Obfuscation", choices: ["http", "tls"]),
                Field(key: "obfs-host", title: "Obfuscation host"),
                Field(key: "obfs-uri", title: "HTTP request URI"),
                Field(key: "http-method", title: "HTTP method")
            ]
        case "v2ray-plugin":
            fields = [
                Field(key: "mode", title: "Transport mode", choices: ["websocket"]),
                Field(key: "tls", title: "Use TLS"),
                Field(key: "host", title: "Host"),
                Field(key: "path", title: "Path"),
                Field(key: "mux", title: "Mux concurrency")
            ]
        default:
            return nil
        }
        // Keep escaped or multiline syntax in the raw editor.
        guard !raw.contains("\\"), !raw.contains(where: \.isNewline) else { return nil }
        tokens = raw.isEmpty ? [] : raw.components(separatedBy: ";")
        for field in fields {
            let entries = tokens.filter { Self.key(of: $0) == field.key }
            guard entries.count <= 1 else { return nil }
            guard let token = entries.first, field.key != "tls" else { continue }
            guard let separator = token.firstIndex(of: "=") else { return nil }
            if let choices = field.choices,
               !choices.contains(String(token[token.index(after: separator)...])) { return nil }
        }
    }

    func value(for field: Field) -> String? {
        guard let token = tokens.first(where: { Self.key(of: $0) == field.key }) else { return nil }
        guard let separator = token.firstIndex(of: "=") else { return "" }
        return String(token[token.index(after: separator)...])
    }

    func replacing(_ field: Field, with value: String?) -> String? {
        guard fields.contains(where: { $0.key == field.key }) else { return nil }
        if let value {
            guard !value.contains(";"), !value.contains("\\"), !value.contains(where: \.isNewline),
                  field.choices?.contains(value) ?? true else { return nil }
        }
        var updated = tokens
        let index = updated.firstIndex { Self.key(of: $0) == field.key }
        if let value {
            let token = field.key == "tls" ? field.key : "\(field.key)=\(value)"
            if let index { updated[index] = token } else { updated.append(token) }
        } else if let index {
            updated.remove(at: index)
        }
        return updated.joined(separator: ";")
    }

    private static func key(of token: String) -> String {
        String(token.prefix { $0 != "=" }).trimmingCharacters(in: .whitespaces)
    }
}
