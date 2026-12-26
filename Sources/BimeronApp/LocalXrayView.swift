import BimeronModel
import SwiftUI

struct LocalXrayView: View {
    @Environment(\.colorScheme) private var colorScheme
    let store: LocalXrayStore
    var existing: LocalXrayStore.Snapshot? = nil
    var initialFile: URL? = nil
    var onSave: (LocalXrayStore.Snapshot) -> Void
    private let t: (String) -> String
    private var isClone = false
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""
    @State private var file: URL?
    @State private var snapshot: LocalXrayStore.Snapshot?
    @State private var preview: LocalXraySource?
    @State private var issue: String?
    @State private var admissionNotice: String?
    @State private var jump: Int?
    @State private var inspectionID = UUID()
    @State private var busy = false
    @State private var picking = false
    @State private var restoreGroupFocus = false
    @State private var savedRevisionConflict = false
    @State private var showClone = false
    @State private var showNoUsableEntries = false
    @FocusState private var nameFocused: Bool
    @FocusState private var focused: Bool
    @FocusState private var listFocused: Bool
    @State private var topIndex: Int?

    init(store: LocalXrayStore, existing: LocalXrayStore.Snapshot? = nil, initialFile: URL? = nil,
         translate: @escaping (String) -> String = { $0 },
         onSave: @escaping (LocalXrayStore.Snapshot) -> Void) {
        self.store = store
        self.existing = existing
        self.initialFile = initialFile
        self.onSave = onSave
        t = translate
        _snapshot = State(initialValue: existing)
        _name = State(initialValue: existing?.name ?? "")
        _file = State(initialValue: existing?.file ?? initialFile)
        _preview = State(initialValue: existing?.source)
        if let source = existing?.source, source.origin == .text {
            _text = State(initialValue: String(decoding: source.bytes, as: UTF8.self))
        }
    }

    init(store: LocalXrayStore, cloning source: LocalXrayStore.Snapshot,
         onSave: @escaping (LocalXrayStore.Snapshot) -> Void) {
        self.init(store: store, cloning: source.source, name: source.name, onSave: onSave)
    }

    init(store: LocalXrayStore, cloning preview: LocalXraySource, name: String,
         translate: @escaping (String) -> String = { $0 },
         onSave: @escaping (LocalXrayStore.Snapshot) -> Void) {
        self.init(store: store, translate: translate, onSave: onSave)
        isClone = true
        _name = State(initialValue: Self.displayName(name) + translate(" Copy"))
        _text = State(initialValue: String(decoding: preview.bytes, as: UTF8.self))
    }

    nonisolated static func displayName(_ name: String?) -> String {
        guard let name, !name.isEmpty,
              name.range(of: "https?://", options: [.regularExpression, .caseInsensitive]) == nil else {
            return "Xray"
        }
        return name
    }

    static func entryTitle(_ entry: LocalXraySource.Entry, at index: Int) -> String {
        "\(index + 1). \(displayName(entry.suggestedName))"
    }

    var draftText: String { text }

    // Seed the same view states that Review and Edit produce for hosted rendering.
    init(rendering store: LocalXrayStore, existing: LocalXrayStore.Snapshot? = nil,
         name: String, text: String = "",
         preview: LocalXraySource? = nil, issue: String? = nil, picking: Bool = false,
         translate: @escaping (String) -> String = { $0 }) {
        self.init(store: store, existing: existing, translate: translate, onSave: { _ in })
        _name = State(initialValue: name)
        _text = State(initialValue: text)
        _preview = State(initialValue: preview)
        _issue = State(initialValue: issue)
        _picking = State(initialValue: picking)
    }

    var title: LocalizedStringKey {
        if isClone { return LocalizedStringKey(t("Clone Xray JSON")) }
        return LocalizedStringKey(t(existing?.source.origin == .text ? "Edit Xray JSON" : "XRAY JSON"))
    }

    var allowsNewSourceControls: Bool { existing == nil && !isClone }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(AppPalette.canvas(colorScheme))
            Divider()
            content
                .padding(15)
        }
        .background(AppPalette.surface(colorScheme))
        .buttonStyle(LocalXrayOutlineButtonStyle())
        .frame(width: 622, height: preview == nil && file == nil ? 500 : nil)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onDisappear { inspectionID = UUID() }
        .alert(t("No usable profiles"), isPresented: $showNoUsableEntries) {
            Button(t("OK"), role: .cancel) {}
        } message: {
            Text(t("No usable Xray JSON profiles. Check the outbound connection settings."))
        }
        .sheet(isPresented: $showClone) {
            if let preview {
                LocalXrayView(store: store, cloning: preview, name: name, translate: t, onSave: onSave)
            }
        }
        .onAppear {
            if existing == nil && file != nil { inspect() }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Name"))
            TextField(t("Name"), text: Binding(get: { name.isEmpty ? "" : Self.displayName(name) }, set: { name = $0 }))
                .labelsHidden()
                .textFieldStyle(.plain)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(AppPalette.surface(colorScheme), in: .rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(nameFocused ? Color.accentColor : Color(nsColor: .separatorColor))
                        .allowsHitTesting(false)
                }
                .focused($nameFocused)
                .focusEffectDisabled()
            if preview?.hasUsableEntries == false {
                Label(t("No usable Xray JSON profiles. Check the outbound connection settings."),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            if let preview {
                if preview.isGroup && !picking {
                    Button(t("Open group"), action: openGroup)
                        .focused($focused)
                        .onAppear {
                            guard restoreGroupFocus else { return }
                            restoreGroupFocus = false
                            focused = true
                        }
                        .onKeyPress(.rightArrow) { openGroup(); return .handled }
                }
                if picking {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(preview.entries.indices, id: \.self) { index in
                                let entry = preview.entries[index]
                                Button {
                                    choose(index, in: preview)
                                } label: {
                                    HStack {
                                        Text(Self.entryTitle(entry, at: index))
                                        Spacer()
                                        if let code = entry.rejectionCode { Text(t(Self.diagnosticKey(code))).foregroundStyle(.secondary) }
                                        if preview.selection?.index == index {
                                            Image(systemName: "checkmark").accessibilityHidden(true)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(preview.selection?.index == index ? Color.accentColor.opacity(0.10) : AppPalette.surface(colorScheme))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(preview.selection?.index == index ? .isSelected : [])
                                .disabled(entry.rejectionCode != nil)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .frame(height: CGFloat(min(max(preview.entries.count, 2), 6)) * 30)
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor.opacity(0.20))
                        .allowsHitTesting(false))
                    .scrollPosition(id: $topIndex)
                    .focusable()
                    .focused($listFocused)
                    .onAppear { listFocused = true }
                    .onExitCommand(perform: closeGroup)
                } else {
                    if preview.isGroup { Text(String(format: t("Entries: %lld"), Int64(preview.entries.count))) }
                    if let index = preview.selection?.index {
                        Text(String(format: t("Previewed entry: %lld"), Int64(index + 1)))
                    }
                    if !preview.isGroup, let code = preview.entries.first?.rejectionCode { Text(t(Self.diagnosticKey(code))) }
                }
            } else if let file {
                Text(file.lastPathComponent)
            }
            if file == nil {
                if preview == nil { Text(t("Xray JSON")) }
                LocalXrayEditor(text: Self.draftInput($text, onEdit: invalidateInspection), jump: jump)
                    .frame(maxHeight: preview == nil ? .infinity : 0)
                    .clipped()
                    .opacity(preview == nil ? 1 : 0)
                    .disabled(preview != nil)
                    .accessibilityHidden(preview != nil)
            }
            if let snapshot {
                if let index = snapshot.source.selection?.index {
                    Text(String(format: t("Saved entry: %lld"), Int64(index + 1))).foregroundStyle(.secondary)
                } else {
                    Text(t("No saved entry")).foregroundStyle(.secondary)
                }
            }
            if !picking, let snapshot, let preview, let selection = snapshot.source.selection,
               preview.selection == selection, !savedRevisionConflict {
                Button(t("Check with Core")) { checkAdmission(snapshot) }
            }
            if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            if let admissionNotice { Text(admissionNotice).foregroundStyle(.secondary) }
            if savedRevisionConflict, let snapshot {
                Text(t("The saved version changed or could not be read. Your draft is still open."))
                    .foregroundStyle(.secondary)
                Button(t("Discard Draft and Reload Saved Version")) { reloadSaved(snapshot) }
            }
            HStack {
                if picking {
                    Button(t("Back"), action: closeGroup).keyboardShortcut(.cancelAction)
                    if issue != nil, !savedRevisionConflict, let preview, let index = preview.selection?.index {
                        Button(t("Retry save")) { choose(index, in: preview) }
                    }
                } else {
                    if allowsNewSourceControls {
                        Button(t("Choose file…"), action: chooseFile)
                        if file != nil { Button(t("Use text")) { file = nil; preview = nil; invalidateInspection() } }
                    }
                    if preview?.origin == .text { Button(t("Edit")) { preview = nil; invalidateInspection() } }
                    if snapshot != nil && preview != nil && !savedRevisionConflict {
                        Button(t("Clone…")) { showClone = true }
                    }
                    if file != nil && (snapshot == nil || snapshot?.source.isGroup == true) {
                        Button(t("Reload"), action: inspect)
                    }
                    Spacer()
                    if preview == nil {
                        Button(t("Review"), action: inspect).keyboardShortcut(.defaultAction)
                    } else {
                        Button(t(isClone ? "Clone" : "Save"), action: save).keyboardShortcut(.defaultAction)
                            .disabled(savedRevisionConflict || preview?.hasUsableEntries != true
                                      || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Button(t("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    static func draftInput(_ text: Binding<String>, onEdit: @escaping () -> Void) -> Binding<String> {
        Binding(get: { text.wrappedValue }, set: {
            text.wrappedValue = $0
            onEdit()
        })
    }

    private func invalidateInspection() {
        admissionNotice = nil
        inspectionID = UUID()
        issue = nil
        jump = nil
    }

    private func openGroup() { picking = preview?.isGroup == true }
    private func closeGroup() {
        restoreGroupFocus = true
        picking = false
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        preview = nil
        inspect()
    }

    nonisolated static func inspectDraft(file: URL?, text: String, previous: LocalXraySource?) throws -> LocalXraySource {
        let scoped = file?.startAccessingSecurityScopedResource() == true
        defer { if scoped { file?.stopAccessingSecurityScopedResource() } }
        let bytes = try file.map(LocalXraySource.readFile) ?? Data(text.utf8)
        let origin: LocalXraySource.Origin = file == nil ? .text : .file
        if let previous, previous.origin == origin, origin == .text || previous.isGroup {
            return try previous.replacing(with: bytes, from: origin, inspect: LocalXrayCatalog.inspect)
        }
        return try LocalXraySource(origin: origin, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    }

    static func diagnosticKey(_ code: String) -> String {
        switch code {
        case "entry_invalid": "Invalid Xray entry."
        case "duplicate_key": "The Xray entry has duplicate keys."
        case "unsupported_xray_record_version": "Unsupported Xray record version."
        case "unsupported_xray_feature": "Unsupported Xray feature."
        case "unresolved_outbound_tag": "An outbound reference could not be resolved."
        case "source_limit_exceeded": "The Xray record exceeds 64 KiB."
        case "source_read_failed": "Could not read the Xray source."
        default: "Xray verification failed."
        }
    }

    nonisolated static func inspectionMessage(
        _ failure: LocalXraySource.Failure, translate: (String) -> String = { $0 }
    ) -> String {
        switch failure {
        case .invalidFile: translate("Choose a readable regular file.")
        case .changedShape: translate("The file must still contain an array. The previous group was kept.")
        case .tooLarge: translate("The Xray source exceeds 4 MiB.")
        case .invalidUTF8: translate("The Xray source must be UTF-8.")
        case .emptyGroup: translate("The Xray array must contain at least one entry.")
        case .unavailable: translate("The previous selection is no longer available.")
        case .stale: translate("The source changed. Review it again.")
        case .wrongOrigin: translate("This source cannot be replaced from that input.")
        case .syntax(let line, let column): String(format: translate("Invalid JSON at line %lld, column %lld."), Int64(line), Int64(column))
        }
    }

    private func inspect() {
        guard !busy else { return }
        admissionNotice = nil
        let requestID = UUID()
        inspectionID = requestID
        issue = nil
        jump = nil
        busy = true
        let previous = preview ?? snapshot?.source
        Task { [file, text] in
            defer { busy = false }
            do {
                let result = try await Task.detached {
                    try Self.inspectDraft(file: file, text: text, previous: previous)
                }.value
                guard inspectionID == requestID else { return }
                if previous?.version != result.version { topIndex = nil }
                preview = result
                if name.isEmpty, !result.isGroup, let suggestedName = result.entries.first?.suggestedName {
                    name = Self.displayName(suggestedName)
                }
                picking = result.isGroup && result.hasUsableEntries
                showNoUsableEntries = !result.hasUsableEntries
            } catch LocalXraySource.Failure.syntax(let line, let column) {
                let caret = file == nil ? await Task.detached {
                    LocalXrayEditor.caret(in: text, line: line, column: column)
                }.value : nil
                guard inspectionID == requestID else { return }
                issue = Self.inspectionMessage(.syntax(line: line, column: column), translate: t)
                    + "\n" + t("Enter a valid Xray JSON object or nonempty array (limit: 4 MiB).")
                jump = caret
            } catch let failure as LocalXraySource.Failure {
                guard inspectionID == requestID else { return }
                issue = Self.inspectionMessage(failure, translate: t)
            } catch {
                guard inspectionID == requestID else { return }
                issue = t("Could not read the Xray source.")
            }
        }
    }

    private func choose(_ index: Int, in source: LocalXraySource) {
        admissionNotice = nil
        do {
            let choice = try source.choosing(index, savedSource: snapshot?.source)
            preview = choice.preview
            if choice.saveImmediately, !savedRevisionConflict, let snapshot {
                persist {
                    try await store.select(index, in: snapshot)
                }
            } else {
                closeGroup()
            }
        } catch { issue = t("Entry unavailable.") }
    }

    private func save() {
        guard !savedRevisionConflict, let preview else { return }
        persist(close: true) {
            try await store.save(name: name, source: preview, file: file, replacing: snapshot)
        }
    }

    nonisolated static func readSavedVersion(_ id: UUID, from store: LocalXrayStore) async throws -> LocalXrayStore.Snapshot {
        try await store.load(id, inspect: LocalXrayCatalog.inspect)
    }

    private func reloadSaved(_ previous: LocalXrayStore.Snapshot) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let latest = try await Self.readSavedVersion(previous.id, from: store)
                snapshot = latest
                preview = latest.source
                name = latest.name
                file = latest.file
                text = latest.source.origin == .text ? String(decoding: latest.source.bytes, as: UTF8.self) : ""
                invalidateInspection()
                topIndex = nil
                if picking { closeGroup() }
                savedRevisionConflict = false
            } catch {
                issue = t("Could not reload the saved version. Your draft is still open.")
            }
        }
    }

    private func checkAdmission(_ saved: LocalXrayStore.Snapshot) {
        admissionNotice = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await LocalXrayAdmission.checkBundled(saved, in: store)
                admissionNotice = t("Core accepted the selected record for offline verification.")
            } catch let rejection as LocalXrayAdmission.Rejection {
                admissionNotice = t("Core rejected the selected record.") + " " + t(Self.diagnosticKey(rejection.code.rawValue))
            } catch LocalXraySource.Failure.stale {
                admissionNotice = t("The source changed. Review it again.")
            } catch is CancellationError {
                return
            } catch {
                admissionNotice = t("Offline Xray verification is unavailable in this Core.")
            }
        }
    }

    private func persist(close: Bool = false, _ action: @escaping @MainActor () async throws -> LocalXrayStore.Snapshot) {
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            let scoped = file?.startAccessingSecurityScopedResource() == true
            defer { if scoped { file?.stopAccessingSecurityScopedResource() } }
            do {
                let saved = try await action()
                snapshot = saved
                preview = saved.source
                onSave(saved)
                if close { dismiss() } else { closeGroup() }
            } catch LocalXraySource.Failure.stale {
                if let snapshot {
                    do {
                        let isCurrent = try await store.isCurrent(snapshot)
                        savedRevisionConflict = !isCurrent
                    } catch {
                        savedRevisionConflict = true
                    }
                }
                issue = savedRevisionConflict ? nil : t("The file changed. Reload it before saving.")
            } catch {
                issue = t("Could not save. Your preview is still open. The saved source was unchanged.")
            }
        }
    }
}


struct LocalXrayOutlineButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(minHeight: 28)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .background(configuration.isPressed ? Color.accentColor.opacity(0.10) : AppPalette.surface(colorScheme), in: shape)
            .overlay(shape.strokeBorder(Color.secondary.opacity(isEnabled ? 0.38 : 0.22)))
            .contentShape(shape)
    }
}
