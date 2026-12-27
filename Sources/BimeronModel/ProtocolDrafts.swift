import Foundation

/// Each creation variant owns its complete document and generated parameter values.
public struct ProtocolDrafts: Sendable {
    public private(set) var hasEdits = false
    public private(set) var selected: EditorProtocol = .ss
    private var documents: [EditorProtocol: ConfigDocument] = [:]
    private var parameters: [EditorProtocol: [String: String]] = [:]

    private var defaultedPorts: [EditorProtocol: String] = [:]

    public init(creationDocument: ConfigDocument? = nil) {
        if let creationDocument,
           let blank = try? EditorProtocol.ss.document(name: creationDocument.name, values: [:]),
           creationDocument.text == blank.text {
            defaultedPorts[.ss] = EditorProtocol.ss.defaultPort
        }
    }

    /// Saving a paired profile regenerates AccessKey from the companion document.
    public static func checkPairedAccessKey(_ draft: ConfigDocument, original: ConfigDocument) throws {
        func sections(_ document: ConfigDocument) -> [Data] {
            let text = document.text
            let source = text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]
            var blocks: [Data] = []
            var collecting = false
            var start = source.startIndex
            var lastContentEnd = source.startIndex
            for line in source.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
                let content = line.trimmingCharacters(in: .whitespaces)
                if content.hasPrefix("["), content.hasSuffix("]"), content.count > 2 {
                    if collecting {
                        blocks.append(Data(source[start..<lastContentEnd].utf8))
                    }
                    collecting = content.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) == "AccessKey"
                    if collecting { start = line.startIndex }
                }
                if collecting, !content.isEmpty {
                    lastContentEnd = line.endIndex == source.endIndex ? line.endIndex : source.index(after: line.endIndex)
                }
            }
            if collecting {
                blocks.append(Data(source[start..<lastContentEnd].utf8))
            }
            return blocks
        }
        let baseline = sections(original)
        let edited = sections(draft)
        guard baseline.count == 1, edited == baseline else {
            throw ProfileError.invalid("PairedAccessKey")
        }
    }

    public static func compatibilityIssue(for document: ConfigDocument) -> String? {
        // Core 516f3dd reports combination_unsupported on Security for VLESS WS + REALITY.
        if document.isExplicit, document.accessProtocol == .vless,
           document.value("AccessKey", "Network") == "ws",
           document.value("AccessKey", "Security") == "reality" {
            return "Core requires TLS for VLESS over WebSocket. Select TLS or change the transport to use REALITY."
        }
        return document.editorCompatibilityIssue
    }

    public func portValue(in current: ConfigDocument, showingDefault: Bool = false) -> String {
        let port = current.value("AccessKey", "Port") ?? ""
        if !showingDefault, current.isExplicit, current.value("AccessKey", "Type") == selected.type,
           defaultedPorts[selected] == port { return "" }
        return port
    }

    public mutating func acceptRaw(_ current: ConfigDocument, previous: ConfigDocument) throws {
        guard current.formEditingIssue == nil else { throw ProfileError.invalid("AccessKey") }
        if selected.generated {
            try checkParameterSource(current)
        } else {
            // Raw cannot silently take ownership of another variant's existing draft.
            guard current.isExplicit,
                  !(current.source == "naive" && current.value("AccessKey", "Network") == "quic"),
                  let target = EditorProtocol.allCases.first(where: { !$0.generated && $0.type == current.source })
            else { throw ProfileError.invalid("AccessKey") }
            if target != selected {
                guard documents[target] == nil else { throw ProfileError.invalid("AccessKey") }
                documents[selected] = previous
                selected = target
            }
        }
        acceptRawPort(in: current, previous: previous)
    }

    public mutating func acceptRawPort(in current: ConfigDocument, previous: ConfigDocument) {
        if current.value("AccessKey", "Port") != previous.value("AccessKey", "Port")
            || current.source != previous.source {
            defaultedPorts[selected] = nil
        }
    }

    public mutating func setPort(_ value: String, in current: ConfigDocument) -> ConfigDocument {
        hasEdits = true
        var next = current
        next.set("AccessKey", "Port", value.isEmpty ? selected.defaultPort : value)
        defaultedPorts[selected] = value.isEmpty ? selected.defaultPort : nil
        return next
    }

    public mutating func stepPort(by step: Int, in current: ConfigDocument) -> ConfigDocument {
        guard step == 1 || step == -1,
              let port = Int(portValue(in: current, showingDefault: true)),
              (1...65535).contains(port), (1...65535).contains(port + step)
        else { return current }
        return setPort(String(port + step), in: current)
    }

    public func value(_ key: String) -> String {
        parameters[selected]?[key] ?? (selected == .vmess ? ["VMessSecurity": "auto", "VMessNetwork": "tcp", "VMessTLS": "tls"][key] : nil) ?? ""
    }

    public mutating func recordEdits() { hasEdits = true }

    public mutating func select(_ target: EditorProtocol, current: ConfigDocument) throws -> ConfigDocument {
        if current.formEditingIssue != nil { throw ProfileError.invalid("AccessKey") }
        try checkParameterSource(current)
        if current.value("AccessKey", "Port") != defaultedPorts[selected]
            || !current.isExplicit || current.value("AccessKey", "Type") != selected.type {
            defaultedPorts[selected] = nil
        }
        documents[selected] = current
        if documents[target] == nil, !target.generated { defaultedPorts[target] = target.defaultPort }
        var next = try documents[target] ?? target.document(name: current.name, values: [:])
        next.set("Profile", "Name", current.name)
        selected = target
        return next
    }

    /// Parameter bindings are safe only while Raw still contains their generated source.
    public func checkParameterSource(_ current: ConfigDocument) throws {
        guard selected.generated else { return }
        let expected = try generatedDocument(name: current.name)
        guard !current.isExplicit, current.source == expected.source, current.accessKey == expected.accessKey else {
            throw ProfileError.invalid("GeneratedAccessKey")
        }
    }

    /// Raw saves are authoritative; form saves must represent the latest parameter values.
    public func checkSave(_ current: ConfigDocument, raw: Bool) throws {
        if !raw { try checkParameterSource(current) }
        try current.validateLocally()
    }

    public func restoringGeneratedSource(in current: ConfigDocument) throws -> ConfigDocument {
        let generated = try generatedDocument(name: current.name)
        var restored = current
        try restored.restoreGeneratedSource(generated.source, value: generated.accessKey)
        return restored
    }

    public mutating func set(_ key: String, value: String, name: String) throws -> ConfigDocument {
        hasEdits = true
        parameters[selected, default: [:]][key] = value
        return try generatedDocument(name: name)
    }

    public func generatedDocument(name: String) throws -> ConfigDocument {
        try selected.document(name: name, values: parameters[selected] ?? [:])
    }
}
