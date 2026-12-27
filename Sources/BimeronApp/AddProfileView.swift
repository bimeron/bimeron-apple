import AppKit
import BimeronModel
import BimeronSSHAuth
import SwiftUI
import UniformTypeIdentifiers

struct AddProfileView: View {
    @Bindable var model: AppModel
    var openXray: (URL?) -> Void = { _ in }
    var create: () -> Void = {}
    var createWireGuard: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var keyFocused: Bool
    @State private var draft = AddProfileDraft()
    @State private var showingHelp = false
    @State private var busy = false
    @State private var subscriptionTask: Task<Void, Never>?
    @State private var confirmingImport = false
    @State private var downloadError: String?
    private let fixtureDownload: Bool
    @State private var subscriptionID: UUID?
    @State private var subscriptionPreview: SubscriptionController.ImportPreview?
    @State private var showImportDetails = false
    @State private var subscriptionConsent = SubscriptionConsent()
    @State private var received = 0
    @State private var total: Int?
    @State private var issue: String?
    @State private var clipboardKey: String?
    @State private var pasteboardChangeCount = -1
    @State private var sshIdentityPath = ""
    @State private var sshKnownHostsPath = ""
    @State private var sshIdentityIssue: String?
    @State private var sshKnownHostsIssue: String?
    @State private var sshDefaults = (identity: "", knownHosts: "")

    private let observesLiveInput: Bool
    private let subscriptionController: SubscriptionController

    init(model: AppModel, openXray: @escaping (URL?) -> Void = { _ in },
         create: @escaping () -> Void = {}, createWireGuard: (() -> Void)? = nil,
         initialDraft: AddProfileDraft = .init(),
         clipboardSuggestion: String? = nil, importPreview: SubscriptionController.ImportPreview? = nil,
         initiallyShowsImportDetails: Bool = false, initialDownloadError: SubscriptionFailure? = nil,
         fixtureDownload: Bool = false, observesLiveInput: Bool = true,
         subscriptionController: SubscriptionController? = nil) {
        self.model = model
        self.subscriptionController = subscriptionController ?? model.subscriptionController
        self.openXray = openXray
        self.create = create
        self.createWireGuard = createWireGuard
        self.observesLiveInput = observesLiveInput
        self.fixtureDownload = fixtureDownload
        _downloadError = State(initialValue: initialDownloadError.map { SubscriptionController.message(for: $0) })
        _received = State(initialValue: fixtureDownload ? 24 : 0)
        _total = State(initialValue: fixtureDownload ? 64 : nil)
        _draft = State(initialValue: initialDraft)
        _clipboardKey = State(initialValue: clipboardSuggestion)
        _subscriptionPreview = State(initialValue: importPreview)
        _showImportDetails = State(initialValue: initiallyShowsImportDetails)
        _busy = State(initialValue: importPreview != nil || fixtureDownload)
    }

    private var isSSH: Bool { AccessProtocol(key: ProfileInput.normalized(draft.input)) == .ssh }
    @State private var enteringWireGuardText = false

    private var canSave: Bool { !busy && downloadError == nil && draft.action != nil }

    private var ink: Color { colorScheme == .light ? AddProfileColors.ink : .primary }
    private var muted: Color { colorScheme == .light ? AddProfileColors.muted : .secondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.t("Add profile"))
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .padding(.horizontal, 14)
                .background(colorScheme == .light ? AddProfileColors.banner : Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(AddProfileColors.border).frame(height: 1)
                }
                .padding(.horizontal, -14)
                .padding(.top, -15)
            if draft.showsName {
                Text(model.t(draft.purpose == .subscription ? "Subscription" : "Profile name"))
                TextField(model.t(draft.purpose == .subscription ? "Subscription" : "Profile name"), text: Binding(
                    get: { draft.name },
                    set: { draft.name = $0; draft.nameEdited = true; issue = nil }
                ))
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 10) {
                Text(model.t("Paste a connection or subscription link, or choose a file"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .foregroundStyle(muted)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Button { showingHelp.toggle() } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(colorScheme == .light ? AddProfileColors.blue : Color.accentColor)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.t("Import help and WireGuard actions"))
                .accessibilityHint(model.t("Shows supported links and files and WireGuard options."))
                .popover(isPresented: $showingHelp, arrowEdge: .bottom) {
                    Self.helpContent(translate: model.t, wireGuardText: $enteringWireGuardText,
                                     createWireGuard: createWireGuard.map { create in
                                         { showingHelp = false; create() }
                                     })
                }
            }
            HStack {
                if enteringWireGuardText {
                    TextEditor(text: $draft.input)
                        .font(.body.monospaced())
                        .frame(minHeight: 100)
                        .accessibilityLabel(model.t("WireGuard configuration text"))
                        .onChange(of: draft.input) { issue = nil }
                } else {
                    TextField(model.t("Link or file path"), text: $draft.input,
                              prompt: Text(model.t("Link or file path")).foregroundStyle(muted))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background(colorScheme == .light ? Color.white : Color(nsColor: .textBackgroundColor),
                                in: .rect(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(keyFocused ? AddProfileColors.blue : AddProfileColors.border)
                            .allowsHitTesting(false)
                    }
                    .focused($keyFocused)
                    .onChange(of: draft.input) { issue = nil }
                }
                Button(model.t("Choose file…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.begin { response in
                        guard response == .OK, let url = panel.url else { return }
                        draft.chooseFile(url)
                    }
                }
            }
            if draft.isFile {
                Text(model.t("For Bimeron access keys, File reads the key from a separate file. The saved profile stores its own Key copy. The original files stay unchanged."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let message = issue ?? draft.problem.map(model.t) {
                Text(message).font(.subheadline).foregroundStyle(.red)
            }
            if let clipboardKey {
                Button {
                    draft.input = clipboardKey
                } label: {
                    Text(model.t("Paste key") + (Self.suggestedName(for: clipboardKey).map { " #\($0)" } ?? ""))
                        .frame(maxWidth: .infinity)
                }
            }

            if draft.needsPurpose {
                LabeledContent(model.t("HTTPS link type")) {
                    EditorProtocolPicker(label: model.t("HTTPS link type"), selection: $draft.purpose, choices: [
                        .init(value: .undecided, title: model.t("Choose a purpose")),
                        .init(value: .subscription, title: model.t("Subscription")),
                        .init(value: .proxy, title: model.t("Proxy"))
                    ])
                    .fixedSize()
                }
                .onChange(of: draft.purpose) { issue = nil }
            }
            if draft.showsName && draft.purpose != .subscription {
                LabeledContent(model.t("Protocol"), value: ConfigDocument.protocolName(for: ProfileInput.normalized(draft.input)))
            }

            if isSSH {
                sshFilePicker("SSH private key file (optional)", path: $sshIdentityPath, defaultPath: sshDefaults.identity, role: .identity, error: $sshIdentityIssue)
                sshFilePicker("SSH known_hosts file (optional)", path: $sshKnownHostsPath, defaultPath: sshDefaults.knownHosts, role: .knownHosts, error: $sshKnownHostsIssue)
                Text(model.t("SSH file checks verify this app’s current read access only, not daemon access or host trust."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button(model.t("Create in editor")) { create() }
                    .fixedSize(horizontal: true, vertical: false)
                Button("XRAY JSON") {
                    openXray(draft.xrayFile)
                }
                Spacer(minLength: 12)
                Button {
                    guard canSave, let action = draft.action else { return }
                    switch action {
                    case .downloadSubscription(let url): startSubscription(url); return
                    case .reviewXray(let url): openXray(url); return
                    case .saveProfile: break
                    }
                    if isSSH {
                        sshKnownHostsIssue = sshFileIssue(sshKnownHostsPath, role: .knownHosts)
                        sshIdentityIssue = sshFileIssue(sshIdentityPath, role: .identity)
                        guard sshKnownHostsIssue == nil, sshIdentityIssue == nil else { return }
                    }
                    busy = true
                    Task {
                        if await model.addInput(name: draft.name, input: draft.input, sshIdentityFile: isSSH ? Self.fileURL(for: sshIdentityPath) : nil,
                                           sshKnownHostsFile: isSSH ? Self.fileURL(for: sshKnownHostsPath) : nil) { dismiss() }
                        else {
                            issue = model.alertMessage
                            model.alertMessage = nil
                        }
                        busy = false
                    }
                } label: {
                    Text(model.t(draft.xrayFile != nil ? "Review" : draft.subscriptionURL == nil ? "Save" : "Download subscription"))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(AddProfileButtonStyle(primary: true))
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
                Button(model.t("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 4)
        }
        .disabled(busy || downloadError != nil)
        .opacity(subscriptionPreview == nil && downloadError == nil ? 1 : 0)
        .accessibilityHidden(subscriptionPreview != nil || downloadError != nil)
        .frame(minHeight: subscriptionPreview == nil ? nil : 220)
        .overlay {
            if let downloadError {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.t(downloadError)).font(.headline)
                    HStack {
                        Button(model.t("Retry")) {
                            if case .downloadSubscription(let url)? = draft.action { startSubscription(url) }
                        }
                        Button(model.t("OK")) { self.downloadError = nil }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(AppPalette.surface(colorScheme))
            } else if let preview = subscriptionPreview {
                VStack(alignment: .leading, spacing: 0) {
                    SubscriptionDialogHeader(title: model.t("Confirm import"))
                    VStack(alignment: .leading, spacing: 12) {
                        Text(model.t("Usable profiles") + " · " + String(preview.usableCount))
                        Button(model.t(showImportDetails ? "Hide details" : "Show details")) {
                            showImportDetails.toggle()
                        }
                        if showImportDetails {
                            ScrollView {
                                VStack(alignment: .leading) {
                                    ForEach(preview.entries.indices, id: \.self) { index in
                                        let entry = preview.entries[index]
                                        Text(Self.importEntryTitle(entry, at: index))
                                        if let reason = entry.rejectionCode {
                                            Text(model.t(LocalXrayView.diagnosticKey(reason))).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .frame(minHeight: 60, maxHeight: 140)
                        }
                        HStack {
                            Button(model.t("Import")) { confirmSubscription(preview.id) }
                            Button(model.t("Cancel")) { discardSubscription() }
                        }
                    }
                    .padding(12)
                }
                .padding(.horizontal, -12)
                .padding(.top, -12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AppPalette.surface(colorScheme))
            } else if confirmingImport {
                ProgressView(model.t("Importing subscription"))
                    .padding(24)
                    .background(AppPalette.surface(colorScheme))
            } else if subscriptionTask != nil || fixtureDownload {
                SubscriptionTransferStatus(model: model, received: received, total: total,
                                           consent: subscriptionConsent, title: Self.subscriptionProgressTitle, cancel: discardSubscription)
                    .padding(24)
                    .background(AppPalette.surface(colorScheme))
            }
        }
        .onDisappear {
            if observesLiveInput { discardSubscription() }
        }
        .interactiveDismissDisabled(busy)
        .font(.system(size: 13))
        .foregroundStyle(ink)
        .buttonStyle(AddProfileButtonStyle())
        .padding(.horizontal, 14)
        .padding(.vertical, 15)
        .frame(width: 520)
        .background(AppPalette.surface(colorScheme))
        .onAppear {
            guard observesLiveInput else { return }
            sshDefaults = Self.defaultSSHPaths(in: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh"))
            keyFocused = true
            refreshClipboard()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if observesLiveInput { refreshClipboard() }
        }
    }

    static func importEntryTitle(_ entry: LocalXraySource.Entry, at index: Int) -> String {
        "\(index + 1). \(LocalXrayView.displayName(entry.suggestedName))"
    }

    static func helpContent(translate: (String) -> String, wireGuardText: Binding<Bool>,
                            createWireGuard: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(translate("Supported protocols")).bold()
            Text((AccessProtocol.allCases.flatMap(\.schemes) + ["vpn", "wireguard", "wg"])
                .map { $0 + "://" }.joined(separator: ", "))
            Text(translate("Paste WireGuard or AmneziaWG configuration text."))
            Text(translate("Enter a supported link or choose a Bimeron .conf file."))
            Text(translate("Links and files receive local checks only. Use the editor to validate with Core."))
            Text(translate("Import a local Xray JSON or JSONC source."))
            HStack(spacing: 10) {
                Toggle(translate("WireGuard configuration text"), isOn: wireGuardText)
                if let createWireGuard {
                    Button(translate("Create WireGuard profile"), action: createWireGuard)
                }
            }
            .padding(.top, 3)
        }
        .font(.system(size: 12))
        .frame(width: 540, alignment: .leading)
        .padding(12)
    }

    static let subscriptionProgressTitle = "Downloading subscription…"

    private func startSubscription(_ url: URL) {
        issue = nil
        downloadError = nil
        let name = LocalXrayView.displayName(draft.name.trimmingCharacters(in: .whitespacesAndNewlines))
        let id = UUID()
        subscriptionID = id
        let consent = SubscriptionConsent()
        subscriptionConsent = consent
        busy = true
        showImportDetails = false
        received = 0
        total = nil
        subscriptionTask = Task {
            defer {
                if subscriptionID == id {
                    subscriptionTask = nil
                    if subscriptionPreview == nil { discardSubscription() }
                }
            }
            do {
                let preview = try await subscriptionController.prepareImport(
                    id: id, name: name, url: url, approve: consent.ask
                ) { count, size in
                    guard subscriptionID == id else { return }
                    received = count
                    total = size
                }
                guard subscriptionID == id, !Task.isCancelled else { return }
                subscriptionPreview = preview
            } catch is CancellationError {
                return
            } catch SubscriptionFailure.cancelled {
                return
            } catch {
                if subscriptionID == id {
                    downloadError = SubscriptionController.message(for: error)
                }
            }
        }
    }

    private func confirmSubscription(_ id: UUID) {
        guard subscriptionID == id, subscriptionTask == nil else { return }
        subscriptionPreview = nil
        confirmingImport = true
        subscriptionTask = Task {
            defer { if subscriptionID == id { discardSubscription() } }
            do {
                try await subscriptionController.confirmImport(id: id, in: model.xrayStore())
                guard subscriptionID == id else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                if subscriptionID == id { issue = model.t(SubscriptionController.message(for: error)) }
            }
        }
    }

    private func discardSubscription() {
        if let id = subscriptionID { subscriptionController.discardImport(id: id) }
        subscriptionID = nil
        confirmingImport = false
        subscriptionPreview = nil
        subscriptionConsent.resolve(false)
        subscriptionTask?.cancel()
        subscriptionTask = nil
        busy = false
    }

    static func accepts(_ value: String) -> Bool {
        var draft = AddProfileDraft()
        draft.input = value
        return draft.isFile || draft.xrayFile != nil || draft.isLink
    }

    static func fileURL(for path: String) -> URL? {
        let path = ProfileInput.normalized(path)
        guard !path.isEmpty else { return nil }
        if let url = URL(string: path), url.isFileURL { return url }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    static func defaultSSHPaths(in directory: URL) -> (identity: String, knownHosts: String) {
        func existingPath(_ names: [String]) -> String {
            for name in names {
                let url = directory.appending(path: name)
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    return url.path
                }
            }
            return ""
        }
        return (existingPath(["id_ed25519", "id_ecdsa", "id_rsa"]), existingPath(["known_hosts"]))
    }

    private func sshFilePicker(_ title: String, path: Binding<String>, defaultPath: String, role: SSHFileRole, error: Binding<String?>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(model.t(title))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 205, alignment: .leading)
                TextField(defaultPath.isEmpty ? model.t("File path") : defaultPath, text: path)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(model.t(title))
                    .onChange(of: path.wrappedValue) { _, _ in error.wrappedValue = nil }
                    .onPasteCommand(of: [.fileURL]) { providers in
                        guard let provider = providers.first else { return }
                        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                            let url = (item as? URL) ?? (item as? Data).flatMap {
                                URL(dataRepresentation: $0, relativeTo: nil)
                            }
                            guard let url, url.isFileURL else { return }
                            Task { @MainActor in acceptSSHFile(url.absoluteString, path: path, role: role, error: error) }
                        }
                    }
                Button(model.t("Browse…")) { chooseSSHFile(path, role: role, error: error) }
                    .accessibilityLabel(model.t("Choose file…") + ", " + model.t(title))
            }
            if path.wrappedValue.isEmpty, !defaultPath.isEmpty {
                Button(model.t("Use default")) { acceptSSHFile(defaultPath, path: path, role: role, error: error) }
                    .accessibilityLabel(model.t("Use default") + ", " + model.t(title))
                    .help(defaultPath)
                    .padding(.leading, 213)
            } else if !path.wrappedValue.isEmpty {
                Button(model.t("Remove")) { path.wrappedValue = ""; error.wrappedValue = nil }
                    .accessibilityLabel(model.t("Remove") + ", " + model.t(title))
                    .padding(.leading, 213)
            }
            if let error = error.wrappedValue {
                Text(model.t(error)).font(.subheadline).foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.t(title))
    }

    private func chooseSSHFile(_ path: Binding<String>, role: SSHFileRole, error: Binding<String?>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh", directoryHint: .isDirectory)
        panel.begin { response in
            if response == .OK, let url = panel.url { acceptSSHFile(url.path, path: path, role: role, error: error) }
        }
    }

    private func sshFileIssue(_ candidate: String, role: SSHFileRole) -> String? {
        do {
            _ = try SSHFileSelection.validatedURL(for: candidate, role: role)
            return nil
        } catch let error as SSHFilePreflightError {
            return SSHFileSelection.errorKey(error)
        } catch {
            return "SSH file is missing or is not a regular file."
        }
    }

    private func acceptSSHFile(_ candidate: String, path: Binding<String>, role: SSHFileRole, error: Binding<String?>) {
        error.wrappedValue = sshFileIssue(candidate, role: role)
        guard error.wrappedValue == nil else { return }
        path.wrappedValue = candidate
    }

    private static func suggestedName(for value: String) -> String? {
        let value = ProfileInput.normalized(value)
        guard !value.lowercased().hasPrefix("socks5://") else { return nil }
        return ConfigDocument.suggestedName(for: value)
    }

    private func refreshClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != pasteboardChangeCount else { return }
        pasteboardChangeCount = pasteboard.changeCount
        if let value = pasteboard.string(forType: .string), Self.accepts(value) {
            clipboardKey = value.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            clipboardKey = nil
        }
    }
}

private enum AddProfileColors {
    static let banner = Color(red: 245 / 255, green: 248 / 255, blue: 252 / 255)
    static let border = Color(nsColor: .separatorColor)
    static let ink = Color(red: 36 / 255, green: 37 / 255, blue: 39 / 255)
    static let muted = Color(red: 103 / 255, green: 109 / 255, blue: 120 / 255)
    static let blue = Color(red: 33 / 255, green: 117 / 255, blue: 245 / 255)
}

private struct AddProfileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        let emphasized = primary && isEnabled
        let fill = emphasized ? AddProfileColors.blue : colorScheme == .light
            ? (isEnabled ? Color.white : AddProfileColors.banner) : Color(nsColor: .controlBackgroundColor)
        configuration.label
            .foregroundStyle(emphasized ? Color.white : colorScheme == .light
                             ? (isEnabled ? AddProfileColors.ink : AddProfileColors.muted) : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .frame(minHeight: 30)
            .background(fill, in: .rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(emphasized ? AddProfileColors.blue : AddProfileColors.border)
                    .allowsHitTesting(false)
            }
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
