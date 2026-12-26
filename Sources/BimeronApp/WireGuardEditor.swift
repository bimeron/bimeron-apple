import BimeronCoreCLI
import SwiftUI

/// The host owns the original file or pair. Only a validated snapshot leaves the editor.
struct WireGuardEditor: View {
    let cli: WireGuardCLI
    let backend: WGCapabilities
    let t: (String) -> String
    let accept: (WGDocument) -> Void
    @State private var document: WGDocument
    @State private var raw: String
    @State private var fields: [String: String]
    @State private var versionChange: VersionChange
    private var mode: WGDocument.Mode { versionChange.mode }
    @State private var reserved: [String]
    @State private var showingRaw: Bool
    @State private var visible = Set<String>()
    @State private var request: Task<Void, Never>?
    @State private var error: String
    static let keyGenerationFailure = "Core could not generate the client key pair."
    @State private var publicKey = ""

    init(document: WGDocument, cli: WireGuardCLI, backend: WGCapabilities, translate: @escaping (String) -> String = { $0 },
         initialError: String = "", accept: @escaping (WGDocument) -> Void) {
        self.cli = cli
        self.backend = backend
        self.t = translate
        self.accept = accept
        _error = State(initialValue: initialError)
        _document = State(initialValue: document)
        _raw = State(initialValue: document.text)
        _fields = State(initialValue: document.fields)
        _versionChange = State(initialValue: VersionChange(mode: WGDocument.Mode(rawValue: document.version) ?? .v31))
        _reserved = State(initialValue: Self.bytes(document))
        _showingRaw = State(initialValue: document.fieldsError != nil)
    }

    private static func bytes(_ source: WGDocument) -> [String] {
        let parts = (source.fields["Peer/Reserved"] ?? "").components(separatedBy: ",")
        return parts.count <= 3 ? parts.map { $0.trimmingCharacters(in: .whitespaces) }
            + Array(repeating: "", count: 3 - parts.count) : [parts.joined(separator: ","), "", ""]
    }

    var body: some View {
        VStack {
            HStack {
                Button(t(showingRaw ? "Form" : "Raw")) { update(switchView: true) }
                Spacer()
                Button(t("Apply")) { update(switchView: false) }
            }
            if !backend.supports(showingRaw ? document.version : mode.rawValue) {
                Text(t("This backend does not support the selected WireGuard version.")).foregroundStyle(.red)
            }
            if !error.isEmpty { Text(t(error)).foregroundStyle(.red) }
            ForEach(document.problems.indices, id: \.self) { index in
                let problem = document.problems[index]
                if showingRaw || !shownInForm(problem) {
                    Text(Self.problemSummary(problem, translate: t)).foregroundStyle(.red)
                }
            }
            if showingRaw {
                Text(t("The configuration may contain private keys. Share it only with people you trust."))
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextEditor(text: $raw)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary).allowsHitTesting(false))
            } else {
                form
            }
        }
        .disabled(request != nil)
        .onDisappear { request?.cancel() }
        .alert(t("Remove incompatible settings?"), isPresented: Binding(
            get: { versionChange.pending != nil }, set: { if !$0 { versionChange.cancel() } }
        ), presenting: versionChange.pending) { next in
            Button(t("Remove"), role: .destructive) {
                versionChange.confirm(next, fields: &fields)
            }
            Button(t("Cancel"), role: .cancel) { versionChange.cancel() }
        } message: { next in
            let fields = removals(next).map(\.key).joined(separator: ", ")
            if next == .plain {
                Text(String(format: t("Switching to plain WireGuard will remove: %@. Cancel to keep these settings."), fields))
            } else {
                Text(String(format: t("AmneziaWG %@ does not use these settings: %@. Cancel to keep them."), next.rawValue, fields))
            }
        }
    }

    struct VersionChange {
        private(set) var mode: WGDocument.Mode
        private(set) var pending: WGDocument.Mode?

        init(mode: WGDocument.Mode) {
            self.mode = mode
        }

        mutating func select(_ next: WGDocument.Mode, fields: [String: String]) {
            if WGDocument.removals(for: next, fields: fields).isEmpty {
                mode = next
            } else {
                pending = next
            }
        }

        mutating func cancel() {
            pending = nil
        }

        mutating func confirm(_ next: WGDocument.Mode, fields: inout [String: String]) {
            for edit in WGDocument.removals(for: next, fields: fields) {
                fields[edit.section + "/" + edit.key] = ""
            }
            mode = next
            pending = nil
        }
    }

    private func removals(_ next: WGDocument.Mode) -> [WGEdit] {
        WGDocument.removals(for: next, fields: fields)
    }

    private var form: some View {
        Form {
            Section(t("Interface")) {
                field("Interface", "PrivateKey")
                keyButton(.generate, "Generate key pair")
                keyButton(.derive, "Calculate client public key")
                if !publicKey.isEmpty { Text(publicKey).textSelection(.enabled) }
                ForEach(["Address", "DNS", "MTU", "ListenPort"], id: \.self) { field("Interface", $0) }
            }
            Section(t("Peer")) {
                field("Peer", "PublicKey")
                field("Peer", "PresharedKey")
                keyButton(.preshared, "Generate preshared key")
                field("Peer", "Endpoint")
                field("Peer", "AllowedIPs")
                Text(t("Enter comma-separated prefixes, e.g. 0.0.0.0/0, ::/0.")).font(.caption)
                field("Peer", "PersistentKeepalive")
                LabeledContent(t("Reserved")) {
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { i in
                            TextField("", text: $reserved[i], prompt: Text("0–255"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.center)
                                .frame(width: 56)
                                .accessibilityLabel(String(format: t("Byte %lld"), Int64(i + 1)))
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                if (try? WGEdit.reserved(reserved)) == nil {
                    Text(t("Enter all three bytes (0–255) or clear all three.")).foregroundStyle(.red)
                } else {
                    fieldProblem("Peer", "Reserved")
                }
            }
            Section(t("AmneziaWG")) {
                Text(t("Choose the server’s AmneziaWG version. Its settings must match the server."))
                    .font(.caption).foregroundStyle(.secondary)
                Picker(t("Version"), selection: Binding(get: { mode }, set: { next in
                    versionChange.select(next, fields: fields)
                })) {
                    ForEach(WGDocument.Mode.allCases, id: \.self) { item in
                        Text(item == .plain ? t("None (plain WireGuard)") : item.rawValue).tag(item)
                    }
                }
                ForEach(mode.keys, id: \.self) { field("Interface", $0) }
            }
        }.formStyle(.grouped)
    }

    @ViewBuilder private func field(_ section: String, _ key: String) -> some View {
        let path = section + "/" + key
        let value = Binding(get: { fields[path] ?? "" }, set: {
            fields[path] = $0
            if key == "PrivateKey" { publicKey = "" }
        })
        let title = t(Self.fieldTitle(section, key))
        LabeledContent(title) {
            fieldControl(key, title: title, value: value)
        }
        fieldProblem(section, key)
    }

    static func fieldTitle(_ section: String, _ key: String) -> String {
        switch (section, key) {
        case ("Interface", "PrivateKey"): "Private key"
        case ("Interface", "Address"): "Tunnel addresses"
        case ("Interface", "ListenPort"): "Listen port"
        case ("Interface", "HeaderProtectionKey"): "Header protection key"
        case ("Peer", "PublicKey"): "Server public key"
        case ("Peer", "PresharedKey"): "Preshared key"
        case ("Peer", "Endpoint"): "Server endpoint"
        case ("Peer", "AllowedIPs"): "Allowed IP prefixes"
        case ("Peer", "PersistentKeepalive"): "Keepalive (seconds)"
        default: key
        }
    }

    private func shownInForm(_ problem: WGProblem) -> Bool {
        guard let field = problem.field else { return false }
        switch problem.section {
        case "Interface": return ["PrivateKey", "Address", "DNS", "MTU", "ListenPort"].contains(field) || mode.keys.contains(field)
        case "Peer": return ["PublicKey", "PresharedKey", "Endpoint", "AllowedIPs", "PersistentKeepalive", "Reserved"].contains(field)
        default: return false
        }
    }

    static func problemSummary(_ problem: WGProblem, translate: (String) -> String) -> String {
        let message = translate(problemMessage(problem))
        guard let field = problem.field else { return message }
        let title = translate(fieldTitle(problem.section ?? "", field))
        return String(format: translate("%1$@: %2$@"), title, message)
    }

    static func problemMessage(_ problem: WGProblem) -> String {
        switch problem.code {
        case "wireguard_key_invalid": "Enter a valid 32-byte key encoded in Base64."
        case "wireguard_allowed_ips_invalid": "Enter comma-separated IPv4 or IPv6 prefixes."
        case "value_required": "This value is required."
        default: "Core rejected this change."
        }
    }

    static func rejectionMessage(_ problems: [WGProblem], failureMessage: String? = nil) -> String {
        failureMessage ?? problems.first.map(problemMessage) ?? "Core rejected this change."
    }

    @ViewBuilder private func fieldProblem(_ section: String, _ key: String) -> some View {
        if let problem = document.problems.first(where: { $0.section == section && $0.field == key }) {
            Text(t(Self.problemMessage(problem))).font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder private func fieldControl(_ key: String, title: String, value: Binding<String>) -> some View {
        if ["RandomTrailers", "DisableCookies"].contains(key) {
            let normalized = Binding(get: {
                switch value.wrappedValue.lowercased() {
                case "on", "1", "true": "true"
                case "off", "0", "false": "false"
                default: value.wrappedValue
                }
            }, set: { value.wrappedValue = $0 })
            Picker(title, selection: normalized) {
                Text(t("Unset")).tag("")
                Text(t("On")).tag("true")
                Text(t("Off")).tag("false")
                if !["", "true", "false"].contains(normalized.wrappedValue) {
                    Text(value.wrappedValue).tag(value.wrappedValue)
                }
            }.labelsHidden()
        } else if ["PrivateKey", "PresharedKey", "HeaderProtectionKey"].contains(key) {
            HStack {
                if visible.contains(key) { TextField("", text: value).accessibilityLabel(title) } else { SecureField("", text: value).accessibilityLabel(title) }
                let revealed = visible.contains(key)
                Button(t(revealed ? "Hide" : "Show")) { visible.formSymmetricDifference([key]) }
                    .accessibilityLabel(String(format: t(revealed ? "Hide value for %@" : "Show value for %@"), title))
            }
        } else {
            TextField("", text: value, axis: .vertical).accessibilityLabel(title)
        }
    }

    @ViewBuilder private func keyButton(_ action: WireGuardCLI.KeyAction, _ title: String) -> some View {
        if cli.capabilities.keyOperations?.contains(action.rawValue) == true {
            Button(t(title)) {
                run(failureMessage: action == .generate ? Self.keyGenerationFailure : nil) {
                    switch action {
                    case .derive:
                        publicKey = try await cli.key(.derive, privateKey: fields["Interface/PrivateKey"])
                    case .generate:
                        let pair = try await cli.generateKeyPair()
                        fields["Interface/PrivateKey"] = pair.privateKey
                        publicKey = pair.publicKey
                    case .preshared:
                        fields["Peer/PresharedKey"] = try await cli.key(.preshared)
                    }
                }
            }
        }
    }

    private func run(failureMessage: String? = nil, _ work: @escaping @MainActor () async throws -> Void) {
        guard request == nil else { return }
        error = ""
        request = Task {
            defer { request = nil }
            do { try await work() }
            catch is CancellationError {}
            catch WGFailure.unsupported { error = "Unsupported by this Core backend." }
            catch WGFailure.rejected(let problems) { error = Self.rejectionMessage(problems, failureMessage: failureMessage) }
            catch { self.error = failureMessage ?? "Unable to apply this change. Check the document and try again." }
        }
    }

    static func updateForm(_ document: WGDocument, fields: [String: String], reserved: [String],
                           cli: WireGuardCLI) async throws -> WGDocument {
        var edits = fields.keys.sorted().compactMap { path -> WGEdit? in
            guard let value = fields[path], value != (document.fields[path] ?? ""),
                  let slash = path.firstIndex(of: "/") else { return nil }
            return WGEdit(String(path[..<slash]), String(path[path.index(after: slash)...]), value)
        }
        if reserved != bytes(document) { edits.append(try WGEdit.reserved(reserved)) }
        return edits.isEmpty ? document : try await cli.edit(document, edits)
    }

    private func update(switchView: Bool) {
        run {
            let next: WGDocument
            if showingRaw {
                next = try await cli.inspect(raw)
            } else {
                next = try await Self.updateForm(document, fields: fields, reserved: reserved, cli: cli)
            }
            try Task.checkCancellation()
            document = next
            raw = next.text
            fields = next.fields
            reserved = Self.bytes(next)
            publicKey = ""
            visible.removeAll()
            if showingRaw { versionChange = VersionChange(mode: WGDocument.Mode(rawValue: next.version) ?? .v31) }
            if next.fieldsError != nil {
                showingRaw = true
                error = "Resolve ambiguous fields in Raw before using the form."
            } else if switchView {
                showingRaw.toggle()
            } else if next.problems.isEmpty {
                guard backend.supports(mode.rawValue) else { throw WGFailure.unsupported }
                _ = try next.validated(for: backend)
                accept(next)
            }
        }
    }
}
