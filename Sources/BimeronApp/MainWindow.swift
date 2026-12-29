import BimeronModel
import SwiftUI

struct MainWindow: View {
    private static let logo = NSImage(contentsOf: Bundle.bimeronResources.url(forResource: "blue-64", withExtension: "png")!)!
    @Bindable var model: AppModel
    let quit: () -> Void
    var providerPromptChannel: ProviderPromptChannel? = nil
    var diagnosticsSession: VPNDiagnosticsSession? = nil
    var providerLatency: ProviderLatencyWire? = nil
    @Environment(\.colorScheme) private var colorScheme
    private enum Creation { case standard, wireGuard }
    @State private var pendingCreation: Creation?
    @State private var newWireGuardContext: EditorView.WireGuardContext?
    @State private var showError = false
    @State private var editorProfile: StoredProfile?
    @State private var creating = false
    @State private var windowWidth: CGFloat = 855
    @State private var hoveredPage: Page?
    @State private var deleteKeyMonitor: Any?
    @State private var sourceGroupOpen = false
    @State private var sourceSelected = false
    @State private var sourceWriting = false

    private struct XraySheet: Identifiable {
        let id = UUID()
        let store: LocalXrayStore
        var existing: LocalXrayStore.Snapshot?
        var file: URL?
        var startsRefreshing = false
    }

    @State private var xraySheet: XraySheet?
    @State private var pendingXray: XraySheet?
    @State private var xrayRevision = UUID()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(AppPalette.border(colorScheme))
                .frame(width: 1)
                .padding(.top, 32)
                .allowsHitTesting(false)
            Group {
                switch model.page {
                case .profiles:
                    ProfilesView(model: model, add: { model.showAdd = true },
                                 edit: { newWireGuardContext = nil; creating = false; editorProfile = $0 },
                                 remove: confirmDelete, subscriptionRevision: xrayRevision,
                                 openSubscription: { openSavedXray($0) },
                                 refreshSubscription: { openSavedXray($0, startsRefreshing: true) },
                                 editLocalXray: { openSavedXray($0) },
                                 sourceGroupChanged: { sourceGroupOpen = $0 },
                                 sourceSelectedChanged: { sourceSelected = $0 },
                                 sourceWriteChanged: { sourceWriting = $0 },
                                 diagnosticsSession: diagnosticsSession, providerLatency: providerLatency)
                case .settings: SettingsView(model: model, quit: quit)
                case .log: LogView(model: model)
                case .about: AboutView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 26)
        }
        .background(AppPalette.canvas(colorScheme))
        .ignoresSafeArea(.container, edges: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .environment(\.vpnDiagnosticsSheetWidth, Self.diagnosticsSheetWidth(for: windowWidth))
        .providerPromptSheets(providerPromptChannel, language: model.language)
        .sheet(isPresented: $model.showAdd, onDismiss: {
            if let pendingXray {
                self.pendingXray = nil
                xraySheet = pendingXray
                return
            }
            let creation = pendingCreation
            pendingCreation = nil
            if creation == .wireGuard {
                model.editingProfile = true
                Task { await openWireGuardDraft() }
                return
            }
            if creation == .standard {
                do {
                    let document = try EditorProtocol.ss.document(name: "", values: [:])
                    creating = true
                    editorProfile = StoredProfile(document: document)
                } catch { model.report(error) }
            }
            if editorProfile == nil { showError = model.alertMessage != nil }
        }) {
            AddProfileView(model: model, openXray: openNewXray, create: { requestCreation(.standard) },
                           createWireGuard: { requestCreation(.wireGuard) })
        }
        .sheet(item: $xraySheet, onDismiss: { model.presentingXray = false }) { sheet in
            if let snapshot = sheet.existing, snapshot.subscription != nil {
                SubscriptionView(model: model, store: sheet.store, onChange: { xrayRevision = UUID() },
                                 snapshot: snapshot, startsRefreshing: sheet.startsRefreshing)
            } else {
                LocalXrayView(store: sheet.store, existing: sheet.existing, initialFile: sheet.file,
                              translate: model.t) { _ in
                    xrayRevision = UUID()
                }
            }
        }
        .onChange(of: model.requestedSubscriptionID, initial: true) { _, id in
            guard let id else { return }
            model.requestedSubscriptionID = nil
            openSavedXray(id)
        }
        .onChange(of: model.subscriptionController.revision) { xrayRevision = UUID() }
        .onChange(of: editorProfile?.id) { _, id in model.editingProfile = id != nil }
        .sheet(item: $editorProfile, onDismiss: {
            newWireGuardContext = nil
            showError = model.alertMessage != nil
        }) { profile in
            if let newWireGuardContext {
                EditorView(model: model, profile: profile, creating: true, wireGuard: newWireGuardContext)
            } else {
                WireGuardProfileEditor(model: model, profile: profile, creating: creating)
                    .frame(width: creating ? Self.creationSheetWidth(for: windowWidth) : nil)
            }
        }
        .alert(model.alertTitle, isPresented: $showError) {
            Button("OK") { model.alertMessage = nil }
        } message: { Text(model.alertMessage ?? "") }
        .onChange(of: model.alertMessage, initial: true) { _, value in
            if !model.showAdd && editorProfile == nil { showError = value != nil }
        }
        .onAppear {
            deleteKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handleProfileKey(event)
            }
        }
        .onDisappear {
            if let deleteKeyMonitor { NSEvent.removeMonitor(deleteKeyMonitor) }
            deleteKeyMonitor = nil
        }
    }

    static func creationSheetWidth(for windowWidth: CGFloat) -> CGFloat {
        min(800, max(680, windowWidth - 40))
    }

    static func diagnosticsSheetWidth(for windowWidth: CGFloat) -> CGFloat {
        min(620, max(520, windowWidth - 140))
    }

    private func requestCreation(_ creation: Creation) {
        pendingCreation = creation
        model.showAdd = false
    }

    private func openWireGuardDraft() async {
        defer { if editorProfile == nil { model.editingProfile = false } }
        guard !model.quitting else { return }
        do {
            let draft = try await model.newWireGuardDraft()
            guard !model.quitting, editorProfile == nil else { return }
            newWireGuardContext = draft.context
            editorProfile = draft.profile
        } catch {
            model.alertMessage = model.t("Unable to create the WireGuard profile.")
        }
    }

    private func openNewXray(_ file: URL?) {
        do {
            pendingXray = XraySheet(store: try model.xrayStore(), file: file)
            model.presentingXray = true
            model.showAdd = false
        } catch { model.report(error) }
    }

    private func openSavedXray(_ id: UUID, startsRefreshing: Bool = false) {
        guard !model.presentingSheet, !model.quitting else { return }
        model.presentingXray = true
        Task {
            do {
                let store = try model.xrayStore()
                let source = try await store.load(id, inspect: LocalXrayCatalog.inspect)
                xraySheet = XraySheet(store: store, existing: source, startsRefreshing: startsRefreshing)
            } catch {
                model.presentingXray = false
                model.report(error)
            }
        }
    }

    private func handleProfileKey(_ event: NSEvent) -> NSEvent? {
        guard model.page == .profiles, !model.showDeleteDialog, model.alertMessage == nil,
              !model.quitting, !sourceGroupOpen, !sourceWriting, NSApp.modalWindow == nil, NSApp.keyWindow?.isMainWindow == true,
              !(NSApp.keyWindow?.firstResponder is NSTextView),
              !model.presentingSheet, editorProfile == nil,
              NSApp.keyWindow?.attachedSheet == nil else { return event }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if sourceSelected, modifiers == [.shift], event.keyCode == 125 || event.keyCode == 126 {
            return nil
        }
        guard model.libraryAvailable else { return event }
        if model.canAdd, event.keyCode == 45, modifiers == [.command, .shift] {
            model.showAdd = true
            return nil
        }
        if event.keyCode == 51,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           model.selected != nil, !sourceSelected {
            confirmDelete()
            return nil
        }
        if event.keyCode == 6, event.modifierFlags.contains(.command),
           event.modifierFlags.intersection([.option, .control]).isEmpty {
            if event.modifierFlags.contains(.shift) {
                guard model.canRedoDelete else { return event }
                Task { await model.redoDelete() }
            } else {
                guard model.canUndoDelete else { return event }
                Task { await model.undoDelete() }
            }
            return nil
        }
        return event
    }

    private func confirmDelete() {
        guard !sourceSelected, !sourceWriting, let window = NSApp.keyWindow else { return }
        Self.confirmDelete(model: model) { alert, complete in
            alert.beginSheetModal(for: window) { response in _ = complete(response) }
        }
    }

    @MainActor static func confirmDelete(
        model: AppModel,
        present: (NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Task<Void, Never>?) -> Void
    ) {
        guard let profile = model.selected, model.canDelete(profile.id), !model.showDeleteDialog else { return }
        model.showDeleteDialog = true
        let alert = NSAlert()
        alert.messageText = model.t("Remove profile?")
        alert.informativeText = profile.document.name
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: model.t("Remove"))
        delete.bezelColor = .systemRed
        delete.keyEquivalent = "\r"
        let cancel = alert.addButton(withTitle: model.t("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        present(alert) { response in
            guard model.showDeleteDialog else { return nil }
            model.showDeleteDialog = false
            guard response == .alertFirstButtonReturn else { return nil }
            return Task { await model.delete(profile) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: Self.logo)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 23, height: 23)
                Text("Bimeron")
                    .font(.system(size: 23, weight: .bold))
                    .frame(height: 23)
            }
                .foregroundStyle(AppPalette.blue)
                .padding(.leading, 14)
                .padding(.top, 65)
                .padding(.bottom, 22)
            ForEach(Page.allCases) { page in
                Button {
                    model.page = page
                } label: {
                    Label(model.t(page.title), systemImage: page.symbol)
                        .font(.system(size: 15))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .foregroundStyle(model.page == page ? AppPalette.blue : .primary)
                        .background(model.page == page ? AppPalette.blue.opacity(0.12) :
                                    hoveredPage == page ? AppPalette.blue.opacity(0.06) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(sourceWriting)
                .padding(.bottom, 4)
                .onHover { inside in
                    if inside { hoveredPage = page }
                    else if hoveredPage == page { hoveredPage = nil }
                }
                .accessibilityAddTraits(model.page == page ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(width: 190)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background {
            WindowDragArea()
                .background(AppPalette.sidebar(colorScheme))
        }
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DraggableView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class DraggableView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
