import BimeronModel
import BimeronCoreCLI
import BimeronGeoData
import SwiftUI

struct EditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var model: AppModel
    let profile: StoredProfile
    let creating: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var document: ConfigDocument
    @State private var networkInput: NetworkDraft?
    @State private var proxyModeConfirmation: ConfigDocument?
    @State private var wireGuardDocument: WGDocument?
    @State private var showWireGuard = false
    private let wireGuard: WireGuardContext?
    #if DEBUG
    private let measureShadowTLS: Bool
    #endif
    private let interfaceObservation: (() -> (snapshot: NetworkInterfaceSnapshot, ownership: VPNProfileOwnership)?)?

    struct WireGuardContext {
        let document: WGDocument
        let cli: WireGuardCLI
        let backend: WGCapabilities
        let save: (ConfigDocument, WGDocument) async throws -> Void
    }
    @State private var rawInput: String?
    @State private var errorLine: Int?
    @FocusState private var focusedField: String?
    @State private var tab: EditorTab
    @State private var issue: String?
    @State private var unavailableRoutingReason: String?
    @State private var busy = false
    @State private var saveTask: Task<Void, Never>?
    @State private var activeFileRequest: FileSelectionRequest?
    @State private var revealKey = false
    @State private var revealVLESSDetails = false
    @State private var saveFailureDetails: String?
    @State private var showSaveFailureDetails = false
    @State private var installedGeoCatalog: GeoLocalDatabase.InstalledCatalog?
    @State private var geoCatalogRetry = GeoCatalogRetry()
    @State private var routingEditing = RoutingRuleEditingState()
    @State private var cancellation = EditorCancellation()
    @State private var confirmRestoreForm = false
    @State private var rawDraftConflict = false
    @State private var drafts: ProtocolDrafts
    private var rawText: String { rawInput ?? document.text }
    private var hasChanges: Bool {
        drafts.hasEdits || networkInput?.hasEditorChanges == true || !rawText.utf8.elementsEqual(profile.document.text.utf8)
    }
    private var creationProtocol: EditorProtocol { drafts.selected }

    init(model: AppModel, profile: StoredProfile, creating: Bool = false, wireGuard: WireGuardContext? = nil, initialTab: EditorTab? = nil,
         initialDrafts: ProtocolDrafts? = nil, measureShadowTLS: Bool = false,
         interfaceObservation: (() -> (snapshot: NetworkInterfaceSnapshot, ownership: VPNProfileOwnership)?)? = nil) {
        self.creating = creating
        #if DEBUG
        self.measureShadowTLS = measureShadowTLS
        #endif
        self.interfaceObservation = interfaceObservation
        self.wireGuard = wireGuard
        _wireGuardDocument = State(initialValue: wireGuard?.document)
        self.model = model
        self.profile = profile
        let drafts = initialDrafts ?? ProtocolDrafts(creationDocument: creating ? profile.document : nil)
        _drafts = State(initialValue: drafts)
        _document = State(initialValue: profile.document)
        let requested: EditorTab = profile.document.formEditingIssue == nil ? (initialTab ?? .general) : .raw
        _tab = State(initialValue: Self.visibleTab(requested, creating: creating, protocolChoice: drafts.selected))
        let syntaxLine = profile.document.syntaxErrorLine
        _errorLine = State(initialValue: syntaxLine)
        _issue = State(initialValue: syntaxLine.map { model.t("Syntax error on line") + " \($0)" })
        _unavailableRoutingReason = State(initialValue: syntaxLine == nil ? profile.document.formEditingIssue : nil)
    }

    private var manualCreation: Bool { creating && wireGuard == nil }
    private static let defaultProxyListener = "127.0.0.1:1080"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.t(creating ? "Create profile" : "Profile settings"))
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(AppPalette.canvas(colorScheme))
                .overlay(alignment: .bottom) { Divider() }
            HStack(spacing: 4) {
                ForEach(Self.tabOrder(access: document.accessProtocol, showsProtocolTab: showsProtocolTab), id: \.self) { item in
                    Button { switchTo(item) } label: {
                        Text(model.t(Self.tabTitle(item, access: document.accessProtocol, pairedWireGuard: wireGuardDocument != nil)))
                            .fontWeight(tab == item ? .semibold : .regular)
                            .foregroundStyle(tab == item ? AppPalette.blue : Color.primary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .overlay(alignment: .bottom) {
                                if tab == item { Rectangle().fill(AppPalette.blue).frame(height: 2) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            .background(alignment: .bottom) { Divider() }
            .padding(.horizontal, 13)
            .padding(.top, 8)
            .disabled(busy)
            Group {
                switch tab {
                case .general:
                    if manualCreation && creationProtocol == .ss { shadowsocksCreation }
                    else { general }
                case .upstream: upstream
                case .network: network
                case .routing: routing.padding()
                case .raw: raw.padding(.horizontal, 20).padding(.vertical, 14)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .disabled(busy)

            if let issue {
                EditorValidationFeedback(message: issue, details: saveFailureDetails,
                                         expanded: $showSaveFailureDetails, translate: model.t)
                    .padding(.horizontal, 20)
            }
            HStack {
                Text(model.t("Core validates saved configurations. Live connections are not checked."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                saveButton
                cancelButton
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(alignment: .top) { Divider() }
        }
        .frame(minWidth: 680, minHeight: 520)
        .frame(idealWidth: 800, idealHeight: 582)
        .background(AppPalette.surface(colorScheme))
        .disabled(proxyModeConfirmation != nil)
        .accessibilityHidden(proxyModeConfirmation != nil)
        .overlay {
            if let original = proxyModeConfirmation {
                ProxyIPv6Confirmation(translate: model.t) { accept in
                    proxyModeConfirmation = nil
                    if Self.resolveProxyIPv6Confirmation(accept, original: original, document: &document,
                                                         manualCreation: manualCreation) {
                        issue = nil
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy || hasChanges || proxyModeConfirmation != nil)
        .onDisappear {
            activeFileRequest = nil
            saveTask?.cancel()
        }
        .onChange(of: rawText) { _, _ in saveFailureDetails = nil }
        .onChange(of: tab) { _, _ in
            activeFileRequest = nil
            revealKey = false
            revealVLESSDetails = false
        }
        .sheet(isPresented: $showWireGuard) {
            if let wireGuard, let wireGuardDocument {
                VStack(alignment: .leading) {
                    WireGuardEditor(document: wireGuardDocument, cli: wireGuard.cli, backend: wireGuard.backend, translate: model.t) { next in
                        self.wireGuardDocument = next
                        drafts.recordEdits()
                        showWireGuard = false
                    }
                    Button(model.t("Cancel")) { showWireGuard = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding()
                .frame(minWidth: 620, minHeight: 500)
            }
        }
        .onChange(of: rawText) { _, value in
            if value != profile.document.text { drafts.recordEdits() }
        }
        .confirmationDialog(model.t("Discard changes?"), isPresented: $cancellation.isConfirming) {
            Button(model.t("Discard changes"), role: .destructive) {
                cancellation.confirm { dismiss() }
            }
            Button(model.t("Keep editing"), role: .cancel) { cancellation.keepEditing() }
        }
        .confirmationDialog(model.t("Discard Raw edits?"), isPresented: $confirmRestoreForm) {
            Button(model.t("Discard Raw edits"), role: .destructive) {
                rawInput = nil
                rawDraftConflict = false
                errorLine = nil
                issue = nil
                tab = visibleTab(.upstream)
            }
            Button(model.t("Keep editing"), role: .cancel) {}
        }
    }

    private var showsProtocolTab: Bool { visibleTab(.upstream) == .upstream }

    private func visibleTab(_ requested: EditorTab) -> EditorTab {
        Self.visibleTab(requested, creating: creating, protocolChoice: creationProtocol)
    }

    static func visibleTab(_ requested: EditorTab, creating: Bool, protocolChoice: EditorProtocol) -> EditorTab {
        if requested == .upstream && creating && protocolChoice == .socks5 { return .general }
        return requested
    }

    static func tabOrder(access: AccessProtocol?, showsProtocolTab: Bool) -> [EditorTab] {
        let common: [EditorTab] = [.general, .network, .routing]
        guard showsProtocolTab else { return common + [.raw] }
        if access == .vless { return [.general, .upstream, .network, .routing, .raw] }
        return common + [.upstream, .raw]
    }

    static func tabTitle(_ tab: EditorTab, access: AccessProtocol?, pairedWireGuard: Bool) -> String {
        guard tab == .upstream else { return tab.title }
        if pairedWireGuard { return "WireGuard" }
        return access == .vless ? "VLESS" : tab.title
    }

    private var showsURI: Bool {
        !(creating && creationProtocol.generated) && !document.isExplicit
            && (AccessProtocol(rawValue: document.source) != nil || document.source == "Key")
    }

    private var cancelButton: some View {
        Button(model.t("Cancel")) {
            cancellation.request(hasChanges: hasChanges, cancelSave: { saveTask?.cancel() }, dismiss: { dismiss() })
        }
        .buttonStyle(EditorOutlineButtonStyle())
        .keyboardShortcut(.cancelAction)
    }

    private var saveButton: some View {
        Button(model.t("Save")) {
            guard !busy else { return }
            save()
        }
            .buttonStyle(EditorOutlineButtonStyle(emphasized: true))
            .disabled(busy)
            .keyboardShortcut(.defaultAction)
    }

    private func creationPicker(inline: Bool = false) -> some View {
        EditorProtocolPicker(label: model.t("Protocol"),
                             selection: Binding(get: { creationProtocol }, set: { changeProtocol($0) }),
                             choices: Self.creationPickerChoices.map {
            .init(value: $0, title: model.t(Self.creationTitle($0)))
        }, inline: inline)
    }

    private var shadowsocksCreation: some View {
        let plugin = document.value("AccessKey", "Plugin") ?? ""
        return ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
                creationRow("Name") { field("Name", "Profile", "Name") }
                creationRow("Protocol") { creationPicker(inline: true) }
                ForEach(ProtocolField.fields(for: .shadowsocks).filter { $0.id != "PluginOpts" }) { item in
                    creationRow(item.id == "Method" ? "Cipher" : item.title) {
                        if let choices = item.choices {
                            protocolPopup(item, choices: choices, blankTitle: "", inlineTitle: item.id == "Method" ? "Cipher" : item.title)
                        } else {
                            protocolField(item)
                        }
                    }
                }
                if plugin.isEmpty && (document.value("AccessKey", "PluginOpts") ?? "").isEmpty {
                    creationRow("Plugin options") {
                        secureField("Plugin options", "AccessKey", "PluginOpts").disabled(true)
                    }
                } else {
                    GridRow {
                        Text(model.t("Plugin options"))
                        VStack(alignment: .leading, spacing: 6) {
                            ShadowsocksPluginOptionsView(plugin: plugin, options: fieldBinding("AccessKey", "PluginOpts"),
                                                        translate: model.t)
                        }
                    }
                }
                creationRow("Mode") {
                    EditorProtocolPicker(label: model.t("Mode"), selection: fieldBinding("Interface", "Mode"), choices: [
                        .init(value: "vpn", title: model.t("System VPN")),
                        .init(value: "proxy", title: model.t("Local SOCKS5"))
                    ], inline: true)
                }
                creationRow("SOCKS5 address") {
                    field("SOCKS5 address", "Interface", "Listen").disabled(document.mode != "proxy")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }

    private func creationRow<Content: View>(_ title: String, inactive: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            Text(model.t(title))
            content()
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 29)
                .background(inactive ? AppPalette.canvas(colorScheme) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(AppPalette.border(colorScheme))
                        .allowsHitTesting(false)
                }
        }
    }

    private var general: some View {
        Form {
            field("Name", "Profile", "Name")
            if creating && wireGuardDocument == nil {
                LabeledContent(model.t("Protocol")) {
                    creationPicker().fixedSize()
                }
                creationFields(general: true)
                if creationProtocol == .ssh { sshFileFields }
            } else {
                LabeledContent(model.t("Key source"), value: keySourceLabel)
                LabeledContent(model.t("Protocol"), value: model.t(document.protocolName))
                explicitGeneralFields
                if showsURI { accessURI }
                if wireGuard == nil, document.source == "File", let path = document.value("AccessKey", "File") {
                    Section {
                        LabeledContent(model.t("Key file"), value: path)
                        Button(model.t("Browse…")) {
                            chooseAccessFile { try document.inlineFile(from: $0) }
                        }
                        .buttonStyle(EditorOutlineButtonStyle())
                        Text(model.t("The selected file will be embedded as a Key when you save."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            LabeledContent(model.t("Mode")) {
                EditorProtocolPicker(label: model.t("Mode"), selection: fieldBinding("Interface", "Mode"), choices: [
                    .init(value: "vpn", title: model.t("System VPN")),
                    .init(value: "proxy", title: model.t("Local SOCKS5"))
                ])
            }
            if document.mode == "proxy" { field("SOCKS5 address", "Interface", "Listen") }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var keySourceLabel: String {
        switch document.source {
        case "File": model.t("Key file")
        case "Key": model.t("Legacy key")
        default: model.t(document.source)
        }
    }

    private var accessURI: some View {
        Section(model.t("Access key")) {
            Toggle(model.t("Show access key"), isOn: $revealKey)
            if revealKey {
                TextField(model.t("Link"), text: fieldBinding("AccessKey", document.source), axis: .vertical)
                    .lineLimit(3...6)
            } else {
                LabeledContent(model.t("Link"), value: document.accessKey.isEmpty ? "—" : "••••••••")
            }
            Text(model.t("The complete link is preserved, including transport and security parameters."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func vlessInspectionValue(field: String, value: String, revealed: Bool) -> String {
        if revealed || ["Server", "Port", "type", "security", "encryption", "flow", "alpn"].contains(field) {
            return value
        }
        return "••••••••"
    }

    @ViewBuilder private var sshFileFields: some View {
        fileField("SSH identity file", "IdentityFile")
        fileField("SSH known_hosts file", "KnownHostsFile")
    }

    static func creationTitle(_ variant: EditorProtocol) -> String {
        switch variant {
        case .ss: "Shadowsocks"
        case .naiveH2: "Naive HTTPS"
        default: variant.rawValue
        }
    }

    static func protocolFieldOrder(_ keys: [String], for access: AccessProtocol?) -> [String] {
        let priority: [String]
        switch access {
        case .vless:
            priority = ["ID", "Network", "Security", "Flow", "ServerName", "Fingerprint",
                        "PublicKey", "ShortID", "SpiderX", "ALPN"]
        case .trojan:
            priority = ["Network", "ServerName", "Security", "ALPN"]
        case .masque:
            priority = ["ServerName", "CAFile", "MASQUEPath"]
        case .hysteria2:
            priority = ["ServerName", "ALPN", "Fingerprint"]
        case .tuic, .vmess:
            priority = ["ServerName", "ALPN", "ID", "Fingerprint", "VMessSecurity", "VMessNetwork", "VMessTLS"]
        default:
            return keys
        }
        let prioritized = priority.filter(keys.contains)
        return prioritized + keys.filter { !prioritized.contains($0) }
    }

    private var upstream: some View {
        Form {
            if wireGuardDocument != nil {
                Button(model.t("Edit WireGuard document…")) { showWireGuard = true }
                    .buttonStyle(EditorOutlineButtonStyle())
            }
            if let compatibility = ProtocolDrafts.compatibilityIssue(for: document) {
                Text(model.t(compatibility)).font(.caption).foregroundStyle(.red)
            }
            creationFields(general: false)
            if !document.vlessInspection.isEmpty {
                Section(model.t("Decoded VLESS (read-only)")) {
                    Toggle(model.t("Show decoded VLESS details"), isOn: $revealVLESSDetails)
                    ForEach(Array(document.vlessInspection.enumerated()), id: \.offset) { _, pair in
                        LabeledContent(model.t(pair.0), value: Self.vlessInspectionValue(field: pair.0, value: pair.1, revealed: revealVLESSDetails))
                    }
                }
            }
            if let protocolType = document.accessProtocol {
                if document.isExplicit {
                    let fields = orderedExplicitProtocolFields(for: protocolType)
                    if !fields.isEmpty {
                        Section {
                            ForEach(fields) { protocolField($0) }
                        } header: {
                            Text(model.t(document.protocolName)).font(.subheadline.weight(.semibold))
                        }
                    }
                }
                if protocolType == .ssh {
                    sshFileFields
                    Text(model.t("SSH requires a trusted known_hosts entry. Password prompts will be available after Core integration."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let notice = protocolNotice {
                    Text(model.t(notice)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if document.isExplicit && document.accessProtocol == .vless {
                Text(model.t("Vision requires TCP with REALITY. Keep transport-specific fields compatible; inactive values are retained and Core rejects conflicts."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if document.isExplicit && document.accessProtocol == .shadowsocks,
               (document.value("AccessKey", "Method") ?? "").hasPrefix("2022-") {
                Text(model.t("SS2022 requires a base64 key of the cipher's exact length."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if creating && [.http, .https].contains(creationProtocol) {
                LabeledContent("ShadowTLS v3", value: model.t("Unavailable for HTTP CONNECT"))
            }
            if canAddShadowTLS || document.hasShadowTLSDraft {
                shadowTLSSection
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var shadowTLSSection: some View {
        let enabled = document.shadowTLSEnabled
        return VStack(alignment: .leading, spacing: 6) {
            Text("ShadowTLS v3").font(.subheadline.weight(.semibold))
                .background { shadowTLSBoundary("header") }
            shadowTLSNote("Additional camouflage for the proxy connection.")
            Toggle(model.t("Use ShadowTLS"), isOn: shadowTLSBinding)
                .toggleStyle(.checkbox)
                .disabled(!canAddShadowTLS && !enabled)
                .padding(.top, 6)
                .background { shadowTLSBoundary("toggle") }
            Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
                creationRow("Handshake server name", inactive: !enabled) {
                    if enabled {
                        field("Handshake server name", "ShadowTLS", "ServerName")
                    } else {
                        TextField(model.t("Handshake server name"), text: .constant(""), prompt: Text(verbatim: ""))
                            .disabled(true)
                    }
                }
                .background { shadowTLSBoundary("sni") }
                GridRow {
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                    shadowTLSNote("The external TLS server name configured for ShadowTLS.")
                }
                creationRow("ShadowTLS password", inactive: !enabled) {
                    if enabled {
                        secureField("ShadowTLS password", "ShadowTLS", "Password")
                    } else {
                        SecureField(model.t("ShadowTLS password"), text: .constant(""), prompt: Text(verbatim: ""))
                            .disabled(true)
                    }
                }
                .background { shadowTLSBoundary("password") }
                GridRow {
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                    shadowTLSNote("A separate password, independent of the inner proxy.")
                }
            }
            shadowTLSNote("Set the ShadowTLS server address and port on the General tab.")
                .padding(.top, 6)
                .background { shadowTLSBoundary("last-row") }
        }
        .listRowBackground(Color.clear)
    }

    private func shadowTLSNote(_ key: String) -> some View {
        Text(model.t(key)).font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func shadowTLSBoundary(_ row: String) -> some View {
        #if DEBUG
        if measureShadowTLS {
            ShadowTLSBoundaryMarker(row: row).allowsHitTesting(false).accessibilityHidden(true)
        }
        #else
        EmptyView()
        #endif
    }

    private static let generalProtocolFields: Set<String> = [
        "Server", "Port", "Username", "Password", "Method", "Prefix", "Plugin", "PluginOpts"
    ]

    @ViewBuilder private func creationFields(general: Bool) -> some View {
        if creating && creationProtocol.generated {
            ForEach(Self.protocolFieldOrder(creationProtocol.fields, for: document.accessProtocol).filter {
                Self.generalProtocolFields.contains($0) == general
                    && Self.generatedFieldIsVisible($0, variant: creationProtocol, value: drafts.value)
            }, id: \.self) { key in
                let field = ProtocolField.generated(key)
                if let choices = field.choices {
                    LabeledContent(model.t(field.title)) {
                        EditorProtocolPicker(label: model.t(field.title), selection: generatedBinding(key),
                                             choices: choices.map {
                            .init(value: $0, title: $0.isEmpty ? model.t("Use default") : $0)
                        })
                        .fixedSize()
                    }
                } else if field.secret {
                    SecureField(model.t(field.title), text: generatedBinding(key))
                } else {
                    TextField(model.t(field.title), text: generatedBinding(key), prompt: key == "Port" ? Text(creationProtocol.defaultPort) : nil)
                        .accessibilityLabel(model.t(field.title))
                        .preference(key: EditorGeneratedTextFields.self, value: [key])
                }
            }
        } else if general {
            explicitGeneralFields
        }
    }

    private func orderedExplicitProtocolFields(for access: AccessProtocol) -> [ProtocolField] {
        let fields = ProtocolField.fields(for: access).filter {
            !Self.generalProtocolFields.contains($0.id) && fieldIsVisible($0)
        }
        return Self.protocolFieldOrder(fields.map(\.id), for: access).compactMap { key in
            fields.first { $0.id == key }
        }
    }

    @ViewBuilder private var explicitGeneralFields: some View {
        if document.isExplicit, let protocolType = document.accessProtocol {
            ForEach(ProtocolField.fields(for: protocolType).filter {
                Self.generalProtocolFields.contains($0.id) && fieldIsVisible($0)
            }) { protocolField($0) }
        }
    }

    static func generatedFieldIsVisible(_ key: String, variant: EditorProtocol, value: (String) -> String) -> Bool {
        guard variant == .vmess, value(key).isEmpty else { return true }
        switch key {
        case "VMessPath", "VMessHost": return ["ws", "grpc", "xhttp"].contains(value("VMessNetwork"))
        case "VMessMode", "VMessExtra": return value("VMessNetwork") == "xhttp"
        case "PublicKey", "ShortID", "SpiderX": return value("VMessTLS") == "reality"
        default: return true
        }
    }

    private func fieldIsVisible(_ field: ProtocolField) -> Bool {
        Self.protocolFieldIsVisible(field.id, in: document)
    }

    static func protocolFieldIsVisible(_ key: String, in document: ConfigDocument) -> Bool {
        func value(_ key: String) -> String { document.value("AccessKey", key) ?? "" }
        // Keep populated inactive fields reachable so users can clear incompatible values.
        if !value(key).isEmpty { return true }
        switch key {
        case "ALPN":
            return document.accessProtocol != .vless || !["", "tcp"].contains(value("Network"))
                || value("Security") != "reality"
        case "PluginOpts": return !value("Plugin").isEmpty
        case "WSPath", "WSHost", "WSEarlyData": return value("Network") == "ws"
        case "GRPCServiceName", "GRPCAuthority", "GRPCMultiMode": return value("Network") == "grpc"
        case "XHTTPMode", "XHTTPPath", "XHTTPHost", "XHTTPExtra": return value("Network") == "xhttp"
        case "PublicKey", "ShortID", "SpiderX": return value("Security") == "reality"
        case "Flow": return ["", "tcp"].contains(value("Network")) && value("Security") == "reality"
        default: return true
        }
    }

    private var protocolNotice: String? {
        switch document.accessProtocol {
        case .ssh, .http, .naive:
            "TCP-only upstream: in VPN mode, DNS uses TCP and other proxied UDP is dropped."
        case .hysteria2:
            "Hysteria2 UDP relay depends on server permissions. QUIC fingerprint options stay in the link."
        case .tuic:
            "TUIC v5 supports stream-mode UDP relay; QUIC datagram mode is not supported."
        case .dynamicShadowsocks:
            "Dynamic keys are fetched by Core at start or reconnect, not periodically during a healthy connection."
        case .shadowsocks where !(document.value("AccessKey", "Plugin") ?? "").isEmpty:
            "Shadowsocks plugins are TCP-only and cannot be combined with ShadowTLS."
        case .vless:
            "VLESS supports TCP, WebSocket, gRPC and XHTTP. Extended XHTTP settings can remain in the link or raw config."
        case .vmess:
            "VMess AEAD settings are stored in the complete vmess:// link, including its encoded JSON."
        default: nil
        }
    }

    private var canAddShadowTLS: Bool {
        !(creating && creationProtocol == .naiveQUIC) && Self.canAddShadowTLS(to: document)
    }

    static func canAddShadowTLS(to document: ConfigDocument) -> Bool {
        document.shadowTLSCompatibilityIssue == nil
            && (document.accessProtocol != .vless || ProtocolDrafts.compatibilityIssue(for: document) == nil)
    }

    private var shadowTLSBinding: Binding<Bool> {
        Binding(get: { document.shadowTLSEnabled }, set: { enabled in
            document.setShadowTLSEnabled(enabled)
            issue = nil
        })
    }

    @ViewBuilder private func protocolField(_ item: ProtocolField) -> some View {
        if creating && item.id == "Port" && document.value("AccessKey", "Type") == creationProtocol.type {
            let showsStoredPort = manualCreation && creationProtocol == .ss
            let port = drafts.portValue(in: document, showingDefault: showsStoredPort)
            let input = TextField(model.t(item.title), text: Binding(
                get: { drafts.portValue(in: document, showingDefault: showsStoredPort) },
                set: { value in
                    document = drafts.setPort(value, in: document)
                    issue = nil
                }
            ), prompt: showsStoredPort ? Text(verbatim: "") : Text(creationProtocol.defaultPort))
                .focused($focusedField, equals: "Port")
            if showsStoredPort {
                HStack(spacing: 4) {
                    input
                    Stepper(model.t(item.title), onIncrement: { stepPort(by: 1) },
                            onDecrement: { stepPort(by: -1) })
                        .labelsHidden()
                        .disabled(Int(port).map { !(1...65535).contains($0) } ?? true)
                }
            } else {
                input
            }
        } else if item.id == "PluginOpts", document.isExplicit, document.accessProtocol == .shadowsocks {
            ShadowsocksPluginOptionsView(plugin: document.value("AccessKey", "Plugin") ?? "",
                                        options: fieldBinding("AccessKey", "PluginOpts"), translate: model.t)
        } else if item.file {
            fileField(item.title, item.id)
        } else if let choices = item.choices {
            LabeledContent(model.t(item.title)) {
                protocolPopup(item, choices: choices, blankTitle: model.t("Default")).fixedSize()
            }
        } else if item.secret {
            secureField(item.title, "AccessKey", item.id)
        } else {
            field(item.title, "AccessKey", item.id)
        }
    }

    private func stepPort(by step: Int) {
        document = drafts.stepPort(by: step, in: document)
        issue = nil
    }

    private func protocolPopup(_ item: ProtocolField, choices: [String], blankTitle: String, inlineTitle: String? = nil) -> some View {
        let current = document.value("AccessKey", item.id) ?? ""
        let options = choices.map { choice in
            EditorProtocolPicker<String>.Choice(
                value: choice, title: choice.isEmpty ? blankTitle : choice,
                enabled: choice == current || Self.canChooseProtocolField(choice, field: item, in: document)
            )
        }
        return EditorProtocolPicker(label: model.t(inlineTitle ?? item.title), selection: protocolPickerBinding(item),
                                    choices: choices.contains(current) ? options : [
            .init(value: current, title: model.t(current.isEmpty ? "Select…" : "Imported value"), enabled: false)
        ] + options, inline: inlineTitle != nil)
    }

    struct FileSelectionRequest: Equatable {
        private let id = UUID()
        let profileID: UUID
        let accessProtocol: AccessProtocol?
        let source: String
        let tab: EditorTab

        func matches(profileID: UUID, document: ConfigDocument, tab: EditorTab) -> Bool {
            self.profileID == profileID && accessProtocol == document.accessProtocol
                && source == document.source && self.tab == tab
        }

        func consume(active: inout Self?, profileID: UUID, document: ConfigDocument, tab: EditorTab) -> Bool {
            guard active == self else { return false }
            active = nil
            return matches(profileID: profileID, document: document, tab: tab)
        }
    }

    private func fileField(_ title: String, _ key: String) -> some View {
        HStack {
            field(title, "AccessKey", key)
            Button(model.t("Choose file…")) {
                chooseAccessFile { document.set("AccessKey", key, $0.path) }
            }
            .buttonStyle(EditorOutlineButtonStyle())
            .accessibilityLabel(model.t("Choose file…") + " " + model.t(title))
        }
    }

    private func chooseAccessFile(_ apply: @escaping (URL) throws -> Void) {
        let request = FileSelectionRequest(profileID: profile.id, accessProtocol: document.accessProtocol,
                                           source: document.source, tab: tab)
        activeFileRequest = request
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard request.consume(active: &activeFileRequest, profileID: profile.id, document: document, tab: tab),
                  !busy, response == .OK, let url = panel.url else { return }
            do {
                try apply(url)
                issue = nil
            } catch {
                issue = model.t(Self.safeValidationSummary(error as? ProfileError ?? .unreadableKey))
            }
        }
    }

    var actualNetworkInterface: String? {
        guard !creating else { return nil }
        if let interfaceObservation {
            guard let observation = interfaceObservation() else { return nil }
            return observation.snapshot.confirmedName(for: profile.id, ownership: observation.ownership)
        }
        return model.connection.confirmedNetworkInterface(for: profile.id)
    }

    private var network: some View {
        NetworkSettingsForm(draft: Binding(get: {
            networkInput ?? NetworkDraft(document, wireGuardFields: wireGuardDocument?.fields)
        }, set: {
            guard tab == .network else { return }
            networkInput = $0
            issue = nil
        }), actualInterface: actualNetworkInterface, translate: model.t)
    }

    private func applyNetworkInput() throws {
        guard let networkInput else { return }
        if networkInput.hasEditorChanges {
            document = try networkInput.documents().profile
        }
        self.networkInput = nil
    }

    private func stageWireGuardNetworkEdits(then next: @escaping @MainActor () -> Void) -> Bool {
        guard let networkInput, networkInput.hasEditorChanges,
              let wireGuard, let wireGuardDocument else { return false }
        do {
            let edits = try networkInput.wireGuardEdits()
            guard !edits.isEmpty else { return false }
            let wrapper = try networkInput.documents().profile
            busy = true
            saveTask = Task {
                do {
                    let updated = try await wireGuard.cli.edit(wireGuardDocument, edits)
                    _ = try updated.validated(for: wireGuard.backend)
                    try Task.checkCancellation()
                    self.wireGuardDocument = updated
                    self.networkInput = nil
                    document = wrapper
                    drafts.recordEdits()
                    busy = false
                    next()
                } catch {
                    busy = false
                    issue = model.t("Unable to apply WireGuard network settings.")
                }
            }
        } catch {
            issue = model.t("Correct the network settings before switching tabs or saving.")
        }
        return true
    }

    private var routing: some View {
        RoutingSection(document: $document, wireGuard: wireGuardDocument != nil,
                       allowedIPs: wireGuardDocument?.fields["Peer/AllowedIPs"],
                       catalog: { GeoLocalDatabase.catalog(for: $0, installed: installedGeoCatalog?.groups[$0]) },
                       installed: { installedGeoCatalog?.groups[$0] }, t: model.t)
            .id(routingEditing.generation)
            .environment(\.locale, Locale(identifier: model.language))
            .environment(\.recheckGeoCatalog, { retry in await refreshGeoCatalog(explicitRetry: retry, readGroups: retry) })
            .task(id: wireGuardDocument == nil) {
                installedGeoCatalog = nil
                geoCatalogRetry.revisit()
                guard wireGuardDocument == nil, !GeoLocalDatabase.routingFixtureEnabled,
                      Bundle.main.url(forAuxiliaryExecutable: "bimeron-core") != nil else { return }
                while !Task.isCancelled {
                    await refreshGeoCatalog()
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                }
            }
            .onDisappear { installedGeoCatalog = nil }
    }

    private func refreshGeoCatalog(explicitRetry: Bool = false, readGroups: Bool = true) async {
        guard !GeoLocalDatabase.routingFixtureEnabled else { return }
        let manifest = try? await GeoLocalDatabase.currentManifest()
        guard !Task.isCancelled else { return }
        if installedGeoCatalog?.manifest != manifest { installedGeoCatalog = nil }
        guard readGroups, installedGeoCatalog == nil, let manifest,
              geoCatalogRetry.begin(manifest, explicitRetry: explicitRetry) else { return }
        defer { geoCatalogRetry.finish() }
        let loaded = try? await GeoLocalDatabase.installedGroups(for: manifest)
        guard !Task.isCancelled else { return }
        installedGeoCatalog = loaded
    }

    private var raw: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.t("Raw config contains credentials. Fields not shown in the form are preserved."))
                .font(.subheadline).foregroundStyle(.secondary)
            if let unavailableRoutingReason {
                RoutingUnavailableNotice(reason: unavailableRoutingReason, t: model.t)
            }
            if rawDraftConflict {
                Button(model.t("Return to previous form draft…")) { confirmRestoreForm = true }
                    .buttonStyle(EditorOutlineButtonStyle())
            }
            if creating && creationProtocol.generated {
                Button(model.t("Restore generated access key")) {
                    do {
                        let parsed = try drafts.restoringGeneratedSource(in: ConfigDocument(rawText))
                        routingEditing.acceptRaw(parsed, replacing: &document)
                        rawInput = nil
                        issue = parsed.accessKey.isEmpty ? model.t("Enter a server and a valid port") : nil
                    } catch ProfileError.invalid("GeneratedAccessKey") {
                        issue = model.t("Keep edited generated links in Raw, or restore the parameter draft before switching.")
                    } catch { showGenerationError(error) }
                }
                .buttonStyle(EditorOutlineButtonStyle())
            }
            ConfigTextEditor(text: Binding(get: { rawText }, set: {
                guard tab == .raw else { return }
                rawInput = $0
                unavailableRoutingReason = nil
                rawDraftConflict = false
                errorLine = nil
                issue = nil
            }), accessibilityLabel: model.t("Raw profile text"), errorLine: errorLine, profileAppearance: true)
                .overlay {
                    Rectangle().strokeBorder(AppPalette.blue).allowsHitTesting(false)
                }
        }
    }

    static let creationPickerChoices = EditorProtocol.allCases

    static func selectCreationProtocol(_ target: EditorProtocol, current: ConfigDocument,
                                       drafts: inout ProtocolDrafts) throws -> ConfigDocument {
        var next = drafts
        let document = try next.select(target, current: current)
        drafts = next
        return document
    }

    static func canChooseProtocolField(_ value: String, field: ProtocolField, in document: ConfigDocument) -> Bool {
        guard field.choices?.contains(value) == true else { return false }
        guard document.isExplicit, document.accessProtocol == .vless else { return true }
        let network = field.id == "Network" ? value : document.value("AccessKey", "Network")
        let security = field.id == "Security" ? value : document.value("AccessKey", "Security")
        return field.id != "Network" && field.id != "Security" || network != "ws" || security != "reality"
    }

    static func applyProtocolPickerChoice(_ value: String, field: ProtocolField, to document: inout ConfigDocument) -> Bool {
        guard canChooseProtocolField(value, field: field, in: document) else { return false }
        if value.isEmpty { document.remove("AccessKey", field.id) }
        else { document.set("AccessKey", field.id, value) }
        return true
    }

    private func protocolPickerBinding(_ field: ProtocolField) -> Binding<String> {
        let origin = tab
        let access = document.accessProtocol
        return Binding(get: { document.value("AccessKey", field.id) ?? "" }, set: { value in
            guard !busy, tab == origin, document.isExplicit, document.accessProtocol == access else { return }
            if Self.applyProtocolPickerChoice(value, field: field, to: &document) {
                issue = nil
            } else {
                issue = model.t("This option is unavailable for the current transport or security settings.")
            }
        })
    }

    private func changeProtocol(_ target: EditorProtocol) {
        guard !busy, creating, tab == .general, target != creationProtocol else { return }
        do {
            let parsed = try ConfigDocument(rawText)
            if let reason = parsed.formEditingIssue { issue = model.t(reason); return }
            let next = try Self.selectCreationProtocol(target, current: parsed, drafts: &drafts)
            activeFileRequest = nil
            routingEditing.acceptRaw(next, replacing: &document)
            issue = nil
        } catch ProfileError.invalid("GeneratedAccessKey") {
            issue = model.t("Keep edited generated links in Raw, or restore the parameter draft before switching.")
        } catch { issue = model.t("Fix the raw config before switching to the form") }
    }

    static func applyGeneratedField(_ key: String, value: String, drafts: inout ProtocolDrafts,
                                    document: inout ConfigDocument) throws -> Bool {
        let generated = try drafts.set(key, value: value, name: document.name)
        document.set("AccessKey", generated.source, generated.accessKey)
        return !generated.accessKey.isEmpty
    }

    private func generatedBinding(_ key: String) -> Binding<String> {
        Binding(get: { drafts.value(key) }, set: { value in
            do {
                let complete = try Self.applyGeneratedField(key, value: value, drafts: &drafts, document: &document)
                issue = complete ? nil : model.t("Enter a server and a valid port")
            } catch { showGenerationError(error) }
        })
    }

    private func showGenerationError(_ error: Error) {
        if case ProfileError.invalid(let field) = error {
            issue = model.t("Check field") + ": " + model.t(field)
        } else {
            issue = model.t("Unable to update protocol settings.")
        }
    }

    private func field(_ title: String, _ section: String, _ key: String) -> some View {
        TextField(model.t(title), text: fieldBinding(section, key),
                  prompt: manualCreation && creationProtocol == .ss && tab == .general ? Text(verbatim: "") : nil)
            .focused($focusedField, equals: section + "." + key)
    }

    private func secureField(_ title: String, _ section: String, _ key: String) -> some View {
        SecureField(model.t(title), text: fieldBinding(section, key),
                    prompt: manualCreation && creationProtocol == .ss && tab == .general ? Text(verbatim: "") : nil)
            .focused($focusedField, equals: section + "." + key)
    }

    private func fieldBinding(_ section: String, _ key: String) -> Binding<String> {
        Binding(get: {
            if section == "ShadowTLS" { return document.shadowTLSValue(key) ?? "" }
            if section == "Interface", key == "Listen", manualCreation, creationProtocol == .ss {
                return Self.shadowsocksCreationListener(in: document)
            }
            if let value = document.value(section, key) { return value }
            switch (section, key) {
            case ("Interface", "Mode"): return "vpn"
            case ("Interface", "IPv6"): return "enable"
            case ("Routing", "Default"): return "proxy"
            default: return ""
            }
        }, set: { value in
            let isAccessSource = section == "AccessKey" && (AccessProtocol(rawValue: key) != nil || key == "Key")
            if section == "ShadowTLS" { document.setShadowTLSValue(key, value) }
            else if section == "Interface", key == "Mode" {
                if Self.proxyModeBlockedByKillSwitch(value, in: document) {
                    issue = model.t("This profile requires traffic protection. Local SOCKS5 cannot be selected.")
                    return
                }
                if Self.requiresProxyIPv6Confirmation(value, in: document) {
                    proxyModeConfirmation = document
                    return
                }
                Self.applyMode(value, to: &document, manualCreation: manualCreation)
            }
            else if value.isEmpty && !isAccessSource { document.remove(section, key) }
            else { document.set(section, key, value) }
            issue = nil
        })
    }

    static func shadowsocksCreationListener(in document: ConfigDocument) -> String {
        document.value("Interface", "Listen") ?? (document.mode == "vpn" ? defaultProxyListener : "")
    }

    static func proxyModeBlockedByKillSwitch(_ mode: String, in document: ConfigDocument) -> Bool {
        mode == "proxy" && document.mode != "proxy" &&
            document.value("Interface", "KillSwitch")?.lowercased() == "true"
    }

    static func requiresProxyIPv6Confirmation(_ mode: String, in document: ConfigDocument) -> Bool {
        mode == "proxy" && document.mode != "proxy" && document.value("Interface", "IPv6") == "disable"
    }

    @discardableResult
    static func resolveProxyIPv6Confirmation(_ accept: Bool, original: ConfigDocument,
                                             document: inout ConfigDocument, manualCreation: Bool) -> Bool {
        guard accept, document == original, requiresProxyIPv6Confirmation("proxy", in: document),
              !proxyModeBlockedByKillSwitch("proxy", in: document) else { return false }
        applyMode("proxy", to: &document, manualCreation: manualCreation)
        document.set("Interface", "IPv6", "enable")
        return true
    }

    static func applyMode(_ mode: String, to document: inout ConfigDocument, manualCreation: Bool) {
        document.setMode(mode)
        if manualCreation, mode == "proxy", document.value("Interface", "Listen") == nil {
            document.set("Interface", "Listen", defaultProxyListener)
        }
    }

    static func acceptRawAccessKey(_ parsed: ConfigDocument, previous: ConfigDocument,
                                   pairedOriginal: ConfigDocument?, creating: Bool,
                                   drafts: inout ProtocolDrafts) throws {
        if let pairedOriginal {
            try ProtocolDrafts.checkPairedAccessKey(parsed, original: pairedOriginal)
        } else if creating {
            try drafts.acceptRaw(parsed, previous: previous)
        }
    }

    private func switchTo(_ target: EditorTab) {
        guard !busy, target != tab else { return }
        if tab == .network {
            if stageWireGuardNetworkEdits(then: { switchTo(target) }) { return }
            do { try applyNetworkInput() }
            catch {
                issue = model.t("Correct the network settings before switching tabs.")
                return
            }
        }
        if tab == .raw && target != .raw {
            do {
                let parsed = try ConfigDocument(rawText)
                if let line = parsed.syntaxErrorLine {
                    errorLine = line
                    issue = model.t("Syntax error on line") + " " + String(line)
                    return
                }
                if let reason = parsed.formEditingIssue {
                    if target == .routing {
                        unavailableRoutingReason = reason
                        issue = nil
                    } else {
                        issue = model.t(reason)
                    }
                    return
                }
                unavailableRoutingReason = nil
                do {
                    try Self.acceptRawAccessKey(parsed, previous: document,
                                               pairedOriginal: wireGuard == nil ? nil : profile.document,
                                               creating: creating, drafts: &drafts)
                } catch ProfileError.invalid("AccessKey") {
                    rawDraftConflict = true
                    issue = model.t("Keep editing in Raw or return to the previous form draft.")
                    return
                }
                rawDraftConflict = false
                rawInput = nil
                errorLine = nil
                routingEditing.acceptRaw(parsed, replacing: &document)
                issue = nil
            }
            catch ProfileError.invalid("PairedAccessKey") {
                issue = model.t("Edit AccessKey in the WireGuard document. Restore the original AccessKey in Raw to continue.")
                return
            }
            catch ProfileError.invalid("GeneratedAccessKey") {
                issue = model.t("Keep edited generated links in Raw, or restore the parameter draft before switching.")
                return
            }
            catch { issue = model.t("Fix the raw config before switching to the form"); return }
        }
        activeFileRequest = nil
        revealKey = false
        revealVLESSDetails = false
        tab = visibleTab(target)
    }

    static func validationDestination(for problem: ProfileError, creating: Bool) -> (tab: EditorTab, field: String?)? {
        switch problem {
        case .invalid("Name"): (.general, "Profile.Name")
        case .missing("Server"): (.general, "AccessKey.Server")
        case .invalid("Port"): (.general, creating ? "Port" : "AccessKey.Port")
        case .invalid("DNS"), .invalid("MTU"): (.network, nil)
        case .invalid("Listen"): (.general, "Interface.Listen")
        case .invalid("AccessKey.File"): (.general, nil)
        case .invalid("VLESS.WebSocketSecurity"): (.upstream, "AccessKey.Security")
        case .invalid("WSEarlyData"): (.upstream, "AccessKey.WSEarlyData")
        case .missing("ShadowTLS.ServerName"): (.upstream, "ShadowTLS.ServerName")
        case .missing("ShadowTLS.Password"): (.upstream, "ShadowTLS.Password")
        case .invalid("ShadowTLS"): (.upstream, nil)
        default: nil
        }
    }

    // Field names in Raw may contain user text. Never include them in validation messages.
    static func safeValidationSummary(_ problem: ProfileError) -> String {
        switch problem {
        case .syntax: "Invalid configuration syntax"
        case .duplicate: "Duplicate configuration entry"
        case .missing: "A required field is missing"
        case .invalid("AccessKey.File"): "Choose a key file in General or edit the source in Raw."
        case .invalid("VLESS.WebSocketSecurity"): "Core requires TLS for VLESS over WebSocket. Select TLS or change the transport to use REALITY."
        case .invalid("WSEarlyData"): "WebSocket early data must be between 0 and 8192."
        case .invalid: "Check the configuration fields"
        case .invalidUTF8: "File must be UTF-8"
        case .tooLarge: "Configuration exceeds 64 KiB"
        case .unreadableKey: "Could not read key file"
        }
    }

    static func safeSaveFailureMessage(_ message: String?, translate: (String) -> String) -> String {
        let known = [
            "Core validation cancelled", "Core validation is unavailable", "Core validation timed out",
            "Core rejected the configuration", "Profile changed; reopen it before saving",
            "Staged profile changed; try saving again"
        ].map(translate)
        if let message, known.contains(message) { return message }
        return translate("Unable to save the profile.")
    }

    static func saveFailureFeedback(_ message: String?, translate: (String) -> String) -> (message: String, details: String) {
        (safeSaveFailureMessage(message, translate: translate),
         translate("The profile was not saved. Your edits are still in the editor."))
    }

    private func save() {
        activeFileRequest = nil
        saveFailureDetails = nil
        showSaveFailureDetails = false
        if stageWireGuardNetworkEdits(then: save) { return }
        do {
            try applyNetworkInput()
            let parsed = try ConfigDocument(rawText)
            if tab != .raw, let compatibility = ProtocolDrafts.compatibilityIssue(for: parsed) {
                tab = visibleTab(.upstream)
                issue = model.t(compatibility)
                saveFailureDetails = model.t("Review the transport and security settings on the protocol tab.")
                return
            }
            if wireGuard != nil {
                try ProtocolDrafts.checkPairedAccessKey(parsed, original: profile.document)
            } else {
                if creating { try drafts.checkSave(parsed, raw: tab == .raw) }
                else { try parsed.validateLocally() }
            }
            busy = true
            saveTask = Task {
                if let wireGuard, let wireGuardDocument {
                    defer { busy = false }
                    do {
                        _ = try wireGuardDocument.validated(for: wireGuard.backend)
                        try await wireGuard.save(parsed, wireGuardDocument)
                        dismiss()
                    } catch {
                        issue = model.t("Unable to save the WireGuard profile.")
                    }
                    return
                }
                let ok = creating ? await model.create(parsed) : await model.save(StoredProfile(id: profile.id, document: parsed), original: profile)
                busy = false
                // A committed save remains successful even if cancellation arrives during reload.
                if ok { dismiss() }
                else {
                    let feedback = Self.saveFailureFeedback(model.alertMessage, translate: model.t)
                    issue = feedback.message
                    saveFailureDetails = feedback.details
                    model.alertMessage = nil
                }
            }
        } catch ProfileError.invalid("PairedAccessKey") {
            tab = .raw
            issue = model.t("Edit AccessKey in the WireGuard document. Restore the original AccessKey in Raw to continue.")
        } catch is NetworkDraft.Field {
            tab = .network
            issue = model.t("Correct the network settings before saving.")
        } catch ProfileError.invalid("GeneratedAccessKey") {
            issue = model.t("Keep edited generated links in Raw, or restore the parameter draft before switching.")
        } catch {
            if case ProfileError.syntax(let line) = error {
                tab = .raw
                errorLine = line
            }
            if let problem = error as? ProfileError, tab != .raw,
               let destination = Self.validationDestination(for: problem, creating: creating) {
                tab = destination.tab
                focusedField = destination.field
            }
            if let problem = error as? ProfileError {
                issue = model.t(Self.safeValidationSummary(problem))
                if case .syntax(let line) = problem {
                    saveFailureDetails = model.t("Syntax error on line") + " " + String(line)
                } else if let destination = Self.validationDestination(for: problem, creating: creating) {
                    let tabTitle = Self.tabTitle(destination.tab, access: document.accessProtocol,
                                                 pairedWireGuard: wireGuardDocument != nil)
                    let label: String
                    switch destination.field {
                    case "Interface.Listen": label = "SOCKS5 address"
                    case "AccessKey.WSEarlyData": label = "WebSocket early data"
                    case "ShadowTLS.ServerName": label = "Handshake server name"
                    case "ShadowTLS.Password": label = "ShadowTLS password"
                    default: label = destination.field?.split(separator: ".").last.map(String.init) ?? tabTitle
                    }
                    saveFailureDetails = model.t("Check field") + ": " + model.t(label)
                }
            } else {
                issue = model.t("Unable to save the profile.")
            }
        }
    }
}

#if DEBUG
private struct ShadowTLSBoundaryMarker: NSViewRepresentable {
    let row: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier("editor-shadowtls-" + row)
    }
}

#endif

struct EditorGeneratedTextFields: PreferenceKey {
    static let defaultValue: Set<String> = []

    static func reduce(value: inout Set<String>, nextValue: () -> Set<String>) {
        value.formUnion(nextValue())
    }
}

struct EditorCancellation {
    var isConfirming = false

    mutating func request(hasChanges: Bool, cancelSave: () -> Void, dismiss: () -> Void) {
        cancelSave()
        isConfirming = hasChanges
        if !hasChanges { dismiss() }
    }

    mutating func confirm(dismiss: () -> Void) {
        isConfirming = false
        dismiss()
    }

    mutating func keepEditing() { isConfirming = false }
}

struct EditorValidationFeedback: View {
    @Environment(\.colorScheme) private var colorScheme
    let message: String
    let details: String?
    @Binding var expanded: Bool
    let translate: (String) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if details != nil {
                Text(translate("Cannot save profile")).font(.headline)
            }
            HStack {
                Text(message).foregroundStyle(.red).font(.subheadline)
                if details != nil {
                    Button(translate(expanded ? "Hide details" : "Details")) { expanded.toggle() }
                }
            }
            if expanded, let details {
                Text(details).font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(AppPalette.border(colorScheme)).allowsHitTesting(false)
        }
        .buttonStyle(EditorOutlineButtonStyle())
    }
}

private struct EditorOutlineButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    var emphasized = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .padding(.horizontal, 12)
            .frame(minHeight: 29)
            .foregroundStyle(emphasized ? AppPalette.blue : Color.primary)
            .background(configuration.isPressed ? AppPalette.canvas(colorScheme) : AppPalette.surface(colorScheme), in: shape)
            .overlay {
                shape.strokeBorder(emphasized ? AppPalette.blue : AppPalette.border(colorScheme)).allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.55)
    }
}

// Position-based rule IDs are valid only within one structural generation.
struct RoutingRuleEditingState {
    private(set) var generation = UUID()
    var selection: Int?

    func snapshot(_ rule: RoutingRule) -> RoutingRuleEditingSnapshot {
        RoutingRuleEditingSnapshot(rule: rule, generation: generation)
    }

    mutating func add(to document: inout ConfigDocument) {
        guard document.formEditingIssue == nil else { return }
        document.addRule()
        generation = UUID()
        selection = document.rules.count - 1
    }

    mutating func remove(from document: inout ConfigDocument) {
        guard document.formEditingIssue == nil, let selection,
              document.rules.indices.contains(selection) else { return }
        document.removeRule(selection)
        generation = UUID()
        self.selection = nil
    }

    mutating func move(in document: inout ConfigDocument, by offset: Int) {
        guard document.formEditingIssue == nil, let selection,
              offset == -1 || offset == 1, document.rules.indices.contains(selection) else { return }
        let other = selection.addingReportingOverflow(offset)
        guard !other.overflow, document.rules.indices.contains(other.partialValue) else { return }
        document.moveRule(selection, by: offset)
        generation = UUID()
        self.selection = other.partialValue
    }

    mutating func acceptRaw(_ parsed: ConfigDocument, replacing document: inout ConfigDocument) {
        if parsed.text != document.text {
            generation = UUID()
            selection = nil
        }
        document = parsed
    }
}

struct RoutingRuleEditingSnapshot {
    let rule: RoutingRule
    let generation: UUID

    func read(from document: ConfigDocument, state: RoutingRuleEditingState) -> RoutingRule {
        guard generation == state.generation else { return rule }
        return document.rules.first { $0.id == rule.id } ?? rule
    }

    func write<T>(_ value: T, at keyPath: WritableKeyPath<RoutingRule, T>,
                  to document: inout ConfigDocument, state: RoutingRuleEditingState) {
        guard generation == state.generation, document.formEditingIssue == nil,
              var current = document.rules.first(where: { $0.id == rule.id }) else { return }
        current[keyPath: keyPath] = value
        document.updateRule(current)
    }
}

private extension NetworkDraft {
    var hasEditorChanges: Bool {
        let before = NetworkDraft(original, wireGuardFields: wireGuardFields)
        return name != before.name || mtu != before.mtu || ipv6 != before.ipv6
            || addresses != before.addresses || encrypted != before.encrypted || servers != before.servers
    }
}
