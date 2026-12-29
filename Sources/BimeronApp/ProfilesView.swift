import BimeronModel
import SwiftUI

struct ProfilesView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var keyboardFocused: Bool
    @State private var subscriptionRows: [SubscriptionGroupRow] = []
    @State private var subscriptionLoadFailed = false
    @State private var localRows: [LocalXrayLibraryRow] = []
    @State private var localStore: LocalXrayStore?
    @State private var localLoadFailed = false
    @State private var localRevision = UUID()
    @State private var selectedSource: Source?
    @State private var openedSource: Source?
    @State private var writingSource: Source?
    @State private var compactFooter = false
    @FocusState private var focusedLocalSource: UUID?

    private enum Source: Equatable {
        case local(UUID)
        case subscription(UUID)
    }
    let add: () -> Void
    let edit: (StoredProfile) -> Void
    let remove: () -> Void
    var subscriptionRevision: UUID? = nil
    var openSubscription: ((UUID) -> Void)? = nil
    var refreshSubscription: ((UUID) -> Void)? = nil
    var editLocalXray: ((UUID) -> Void)? = nil
    var sourceGroupChanged: (Bool) -> Void = { _ in }
    var sourceSelectedChanged: (Bool) -> Void = { _ in }
    var sourceWriteChanged: (Bool) -> Void = { _ in }
    var diagnosticsSession: VPNDiagnosticsSession? = nil
    var latencyCapability: StatisticsLatencyCapability? = nil
    var providerLatency: ProviderLatencyWire? = nil

    private var profileSelection: Binding<UUID?> {
        Binding {
            openedSource == nil && selectedSource == nil ? model.selectedID : nil
        } set: { id in
            guard openedSource == nil else { return }
            if id != nil { selectSource(nil) }
            model.selectedID = id
        }
    }

    private var subscriptionSelection: Binding<UUID?> {
        Binding {
            if case .subscription(let id) = selectedSource { return id }
            return nil
        } set: { id in
            selectSource(id.map(Source.subscription))
        }
    }

    private var subscriptionGroup: Binding<UUID?> {
        Binding {
            if case .subscription(let id) = openedSource { return id }
            return nil
        } set: { id in
            guard writingSource == nil else { return }
            if let id { openedSource = .subscription(id) } else { closeSource() }
        }
    }

    private func selectSource(_ source: Source?) {
        selectedSource = source
        sourceSelectedChanged(source != nil)
        if source != nil { model.selectedID = nil }
    }

    private func closeSource() {
        guard writingSource == nil else { return }
        openedSource = nil
    }

    private func sourceWrite(_ source: Source, saving: Bool) {
        if saving {
            guard openedSource == source else { return }
            writingSource = source
        } else {
            guard writingSource == source else { return }
            writingSource = nil
        }
        sourceWriteChanged(saving)
    }

    private func moveAcrossSources(offset: Int) -> Bool {
        let sources = subscriptionRows.filter(\.canOpen).map { Source.subscription($0.id) } +
            localRows.map { Source.local($0.id) }
        if let selectedSource, let index = sources.firstIndex(of: selectedSource) {
            let next = index + offset
            if sources.indices.contains(next) {
                selectSource(sources[next])
            } else if next < 0, let id = model.profiles.last?.id {
                selectSource(nil)
                model.selectedID = id
                keyboardFocused = true
            }
            return true
        }
        if offset > 0, model.selectedID == model.profiles.last?.id, let first = sources.first {
            selectSource(first)
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(model.t("Profiles"))
                    .font(.system(size: 24, weight: .bold))
                Spacer()
                Button(model.t("Diagnostics")) { model.showDiagnostics = true }
                    .disabled(model.presentingSheet)
            }
            .padding(.top, 27)

            if let activation = model.connection.systemTunnel, activation.phase != .ready {
                HStack {
                    Text(model.t(activation.phase.rawValue))
                    Spacer()
                    if activation.canRequest {
                        Button(model.t("Enable VPN extension")) { activation.activate() }
                            .disabled(model.connection.active || model.connection.busy)
                    }
                }
            }

            HStack(spacing: 18) {
                Image(systemName: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.t(model.profilesStatusKey))
                        .font(.headline)
                        .lineLimit(1)
                    if let statusSubtitle {
                        Text(statusSubtitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if model.showsVPNStatusRetry {
                    Button(model.t("Retry")) { Task { await model.refreshVPNStatus() } }
                        .disabled(!model.canRefreshVPNStatus)
                } else if let retry = model.retryNowCommand() {
                    Button(model.t("Retry Now"), action: retry)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    Text(model.t("TRAFFIC"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(windowTraffic)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border(colorScheme)))

            if let reason = model.recoveryReasonKey {
                HStack {
                    Text(model.t(reason)).foregroundStyle(.red)
                    Spacer()
                    if model.canRecover { Button(model.t("Recover VPN")) { Task { await model.confirmVPNRecovery() } } }
                }
            } else if let reason = model.commandErrorKey ?? model.selectedProfileStartErrorKey ?? model.connection.actionErrorKey {
                Text(model.t(reason))
                    .font(.caption).foregroundStyle(.red)
            }

            HStack {
                Text(model.t("Available profiles")).font(.title3.bold())
                Spacer()
                Text(model.t("Profiles") + ": \(model.profiles.count)")
                    .foregroundStyle(.secondary)
            }

            if model.libraryState == .failed {
                HStack {
                    Text(model.t("File operation failed"))
                    Button(model.t("Retry")) { Task { await model.load() } }
                        .disabled(writingSource != nil)
                }
            } else if case .partial(let count) = model.libraryState {
                Text(model.t("Some profiles could not be read") + " (\(count))")
            }

            Group {
                if model.libraryState == .loading {
                    ProgressView(model.t("Loading profiles…"))
                } else if model.libraryState == .failed && subscriptionRows.isEmpty && localRows.isEmpty {
                    Color.clear
                } else if model.profiles.isEmpty && model.libraryState == .ready &&
                            subscriptionRows.isEmpty && localRows.isEmpty &&
                            !subscriptionLoadFailed && !localLoadFailed && openedSource == nil {
                    ContentUnavailableView(model.t("No profiles yet"), systemImage: "square.stack.3d.up",
                                           description: Text(model.t("Add a key or import a configuration")))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scroll in
                        List(selection: profileSelection) {
                            if openedSource == nil {
                                ForEach(model.profiles) { profile in
                                    row(profile)
                                        .tag(profile.id)
                                        .listRowInsets(EdgeInsets())
                                        .listRowBackground(selectionBackground(for: profile.id))
                                        .background(ProfileSelectionStyle())
                                }
                            }
                            if case .local(let id) = openedSource, let localStore {
                                LocalXrayGroupContents(store: localStore, sourceID: id, translate: model.t,
                                                       back: closeSource,
                                                       changed: { localRevision = UUID() },
                                                       savingChanged: { sourceWrite(.local($0), saving: $1) },
                                                       isCurrentGroup: { openedSource == .local($0) },
                                                       focusEntry: { scroll.scrollTo($0) })
                                    .id(id)
                            } else if let openSubscription {
                                SubscriptionGroupsView(model: model, rows: subscriptionRows, loadFailed: subscriptionLoadFailed,
                                                       open: openSubscription, inline: true, groupID: subscriptionGroup,
                                                       refresh: refreshSubscription, selectedSource: subscriptionSelection,
                                                       savingChanged: { sourceWrite(.subscription($0), saving: $1) })
                            }
                            if openedSource == nil, let editLocalXray {
                                if localLoadFailed {
                                    Text(model.t("Could not read the Xray source.")).selectionDisabled()
                                }
                                ForEach(localRows) { source in
                                    let open = {
                                        selectSource(.local(source.id))
                                        openedSource = .local(source.id)
                                    }
                                    let edit = {
                                        selectSource(.local(source.id))
                                        editLocalXray(source.id)
                                    }
                                    LocalXraySourceRow(row: source, translate: model.t,
                                                       selected: selectedSource == .local(source.id),
                                                       select: { selectSource(.local(source.id)) },
                                                       openGroup: open, edit: edit)
                                        .id(source.id)
                                        .focused($focusedLocalSource, equals: source.id)
                                }
                            }
                        }
                        .contextMenu(forSelectionType: UUID.self) { _ in
                            EmptyView()
                        } primaryAction: { ids in
                            guard openedSource == nil, selectedSource == nil,
                                  let id = ids.first, model.selectedID == id else { return }
                            model.performVPNAction(for: id)
                        }
                        .focused($keyboardFocused)
                        .onKeyPress(keys: [.return, .escape, .space, .upArrow, .downArrow], phases: .down) { press in
                            guard NSApp.keyWindow?.isMainWindow == true,
                                  NSApp.modalWindow == nil, !model.presentingSheet,
                                  model.alertMessage == nil else { return .ignored }
                            guard openedSource == nil else { return .ignored }
                            let modifiers = press.modifiers.intersection([.command, .option, .control, .shift])
                            if modifiers.isEmpty, [.upArrow, .downArrow].contains(press.key),
                               moveAcrossSources(offset: press.key == .downArrow ? 1 : -1) {
                                return .handled
                            }
                            if let selectedSource {
                                if modifiers.isEmpty && press.key == .escape {
                                    selectSource(nil)
                                    return .handled
                                }
                                if modifiers.isEmpty, press.key == .return {
                                    switch selectedSource {
                                    case .local(let id):
                                        if localRows.contains(where: { $0.id == id && $0.isGroup }) {
                                            openedSource = .local(id)
                                        } else if localRows.contains(where: { $0.id == id && $0.origin != nil }) {
                                            editLocalXray?(id)
                                        }
                                    case .subscription(let id):
                                        if subscriptionRows.contains(where: { $0.id == id && $0.canOpen }) {
                                            openedSource = .subscription(id)
                                        }
                                    }
                                    return .handled
                                }
                                return modifiers == [.shift] && [.upArrow, .downArrow].contains(press.key)
                                    ? .handled : .ignored
                            }
                            guard keyboardFocused, model.libraryAvailable else { return .ignored }
                            if modifiers == [.shift], [.upArrow, .downArrow].contains(press.key) {
                                let offset = press.key == .downArrow ? 1 : -1
                                Task { await model.moveSelected(by: offset) }
                                return .handled
                            }
                            guard modifiers.isEmpty else { return .ignored }
                            switch press.key {
                            case .return:
                                guard let id = model.selectedID else { return .ignored }
                                model.performVPNAction(for: id)
                            case .escape: model.selectedID = nil
                            case .space:
                                guard let selected = model.selected else { return .ignored }
                                edit(selected)
                            default: return .ignored
                            }
                            return .handled
                        }
                        .onAppear { keyboardFocused = true }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .onChange(of: selectedSource) { _, selected in
                            if case .local(let id) = selected { scroll.scrollTo(id); focusedLocalSource = id }
                            if case .subscription(let id) = selected { scroll.scrollTo(id) }
                        }
                        .onChange(of: openedSource) { previous, current in
                            if current == nil, case .local(let id) = previous {
                                scroll.scrollTo(id)
                                focusedLocalSource = id
                            }
                        }
                        .onChange(of: model.profiles.map(\.id)) { _, _ in
                            if let id = model.selectedID { withAnimation { scroll.scrollTo(id) } }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppPalette.surface(colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border(colorScheme)))

            HStack(spacing: compactFooter && selectedSource != nil ? 6 : 10) {
                if openedSource != nil {
                    Button(model.t("Back"), action: closeSource)
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                        .disabled(writingSource != nil)
                } else {
                    Button(model.t("Add profile"), systemImage: "plus", action: add)
                        .buttonStyle(.bordered)
                        .keyboardShortcut("n", modifiers: .command)
                        .disabled(!model.canAdd)
                    Button(model.t("Remove"), action: remove)
                        .buttonStyle(.bordered)
                        .disabled(selectedSource != nil || (model.selectedID.map { !model.canDelete($0) } ?? true))
                    if case .subscription(let id) = selectedSource,
                       subscriptionRows.contains(where: { $0.id == id && $0.canOpen }) {
                        Button(model.t("Open list")) { openedSource = .subscription(id) }
                            .buttonStyle(.bordered)
                    } else if case .local(let id) = selectedSource,
                              localRows.contains(where: { $0.id == id && $0.isGroup }) {
                        Button(model.t("Open group")) { openedSource = .local(id) }
                            .buttonStyle(.bordered)
                    }
                }
                Spacer(minLength: compactFooter && selectedSource != nil ? 0 : nil)
                let disconnect = model.connection.active && (!model.libraryAvailable || model.selectedID == nil || model.selectedID == model.activeID)
                let targetID = disconnect || model.canCancelPendingConnection || selectedSource != nil ? nil : model.selectedID
                let displayed = model.action(for: targetID)
                let title = model.canCancelPendingConnection ? "Cancel" :
                    model.connection.state == .stopping ? "Disconnecting…" :
                    disconnect ? "Disconnect" : "Connect"
                Button(model.t(title)) {
                    model.performVPNAction(for: targetID, displayed: displayed)
                }
                .buttonStyle(.borderedProminent)
                .tint(disconnect ? .red : AppPalette.blue)
                .disabled(displayed == nil || (selectedSource != nil && !disconnect && !model.canCancelPendingConnection))

            }
            .controlSize(compactFooter && selectedSource != nil ? .small : .large)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: Bool.self) { $0.size.width < 500 } action: { compactFooter = $0 }
        }
        .task(id: subscriptionRevision) {
            guard subscriptionRevision != nil, openSubscription != nil else { return }
            do {
                let rows = try await SubscriptionGroupRow.load(from: model.xrayStore())
                guard !Task.isCancelled else { return }
                subscriptionRows = rows
                if case .subscription(let id) = selectedSource, !rows.contains(where: { $0.id == id }),
                   writingSource == nil {
                    closeSource()
                    selectSource(nil)
                }
                subscriptionLoadFailed = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                subscriptionLoadFailed = true
            }
        }
        .task(id: [subscriptionRevision, localRevision]) {
            guard subscriptionRevision != nil, editLocalXray != nil else { return }
            do {
                let store = try model.xrayStore()
                let rows = try await LocalXrayLibraryRow.load(from: store)
                guard !Task.isCancelled else { return }
                localStore = store
                localRows = rows
                if case .local(let id) = selectedSource, !rows.contains(where: { $0.id == id }),
                   writingSource == nil {
                    closeSource()
                    selectSource(nil)
                }
                localLoadFailed = false
            } catch {
                guard !Task.isCancelled else { return }
                localLoadFailed = true
            }
        }
        .onChange(of: model.selectedID) { _, id in
            guard selectedSource != nil, id != nil, writingSource == nil else { return }
            closeSource()
            selectSource(nil)
        }
        .onChange(of: openedSource) { _, value in sourceGroupChanged(value != nil) }
        .onDisappear {
            sourceGroupChanged(false)
            sourceSelectedChanged(false)
            if writingSource == nil { sourceWriteChanged(false) }
        }
        .sheet(isPresented: $model.showDiagnostics) { diagnostics() }
        .padding(.horizontal, 28)
        .padding(.bottom, 18)
        .background(AppPalette.canvas(colorScheme))
    }

    func diagnostics(selectedTab: VPNDiagnosticsTab = .check) -> VPNDiagnosticsSnapshotView<StatisticsView> {
        VPNDiagnosticsSnapshotView(
            snapshot: model.connection.diagnosticsSnapshot,
            statistics: StatisticsView(snapshot: model.connection.statistics, translate: model.t,
                                       locale: Locale(identifier: model.language), details: model.connection.statisticsDetails,
                                       latencyCapability: latencyCapability, providerLatency: providerLatency),
            translate: model.t, session: diagnosticsSession, selectedTab: selectedTab
        )
    }

    private var statusColor: Color {
        if model.recoveryReasonKey != nil { return .orange }
        return switch model.connection.state {
        case .connected: .green
        case .starting, .connecting, .reconnecting, .stopping: .orange
        case .unknown, .failed, .cleanupUnconfirmed: .orange
        case .stopped: .secondary
        }
    }

    private var windowTraffic: String {
        guard model.connection.state != .unknown else { return "—" }
        return StatisticsPresentation(snapshot: model.connection.statistics)
            .compactTraffic(connected: model.connection.state == .connected,
                            locale: Locale(identifier: model.language))
    }

    private var statusSubtitle: String? {
        if model.recoveryReasonKey != nil { return nil }
        if let reason = model.connection.reason, !reason.isEmpty { return model.t(reason) }
        if model.connection.active, let name = model.connection.profileName {
            return model.t("Active profile") + ": " + name
        }
        if model.connection.state == .unknown { return nil }
        if model.connection.isQuietIdle { return model.t("Select a profile and press Connect.") }
        return nil
    }

    func row(_ profile: StoredProfile) -> some View {
        let selected = model.selectedID == profile.id
        return HStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "circle.fill")
                    .font(.caption2)
                    .foregroundStyle(model.activeID == profile.id ?
                        (model.connection.state == .connected ? Color.green : Color.orange) : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.document.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .lineLimit(1)
                        .accessibilityValue(model.activeID == profile.id ? model.t("Active profile") : "")
                    Text(profile.document.protocolName + " · " + (profile.document.mode == "vpn" ? model.t("System VPN") : model.t("Local proxy")))
                        .font(.subheadline)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 18)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .contentShape(Rectangle())
            .help(profile.document.name)
            if selected {
                Button { edit(profile) } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppPalette.blue)
                        .frame(width: 30, height: 30)
                        .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AppPalette.border(colorScheme)))
                        .padding(.horizontal, 18)
                        .frame(height: 64)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.t("Edit"))
                    .help(model.t("Edit"))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func selectionBackground(for id: UUID) -> some View {
        if model.selectedID == id {
            // Paint the list row, including the space outside its hosted cell.
            let background = colorScheme == .dark
                ? AppPalette.surface(colorScheme)
                : Color(red: 228 / 255, green: 237 / 255, blue: 1)
            background
                .overlay {
                    if colorScheme == .dark { AppPalette.blue.opacity(0.20) }
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(AppPalette.blue).frame(width: 3)
                }
        } else {
            Color.clear
        }
    }

}

private struct ProfileSelectionStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var ancestor = superview
            while let view = ancestor {
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
