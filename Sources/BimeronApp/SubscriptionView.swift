import BimeronModel
import SwiftUI

struct SubscriptionView: View {
    @Environment(\.colorScheme) private var colorScheme
    let model: AppModel
    let store: LocalXrayStore
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: LocalXrayStore.Snapshot
    @State private var editedURL = ""
    @State private var editingURL = false
    @State private var showingIntervals = false
    @FocusState private var focus: FocusTarget?

    private enum FocusTarget: Hashable {
        case editURL, url, interval, openList, listBack, removeCancel, entry(Int)
    }
    @State private var transfer: Task<Void, Never>?
    @State private var consent = SubscriptionConsent()
    @State private var phase = TransferPhase.downloading(received: 0, total: nil)
    @State private var refreshError: String?
    @State private var issue: String?
    @State private var showingEntries = false
    @State private var refreshNotice: RefreshNotice?
    @State private var selectionLost = false
    private let initialDownloadVisible: Bool
    @State private var startsRefreshing = false

    enum TransferPhase: Equatable {
        case downloading(received: Int, total: Int?)
        case validating

        var title: String {
            switch self {
            case .downloading: "Downloading subscription"
            case .validating: "Validating subscription…"
            }
        }

        var progress: (received: Int, total: Int?) {
            switch self {
            case .downloading(let received, let total): (received, total)
            case .validating: (0, nil)
            }
        }
    }

    struct RefreshNotice {
        let url: URL
        let version: Data
        let message: String

        func matches(_ snapshot: LocalXrayStore.Snapshot, draft: String) -> Bool {
            snapshot.source.version == version &&
                snapshot.subscription?.url.absoluteString == url.absoluteString &&
                draft == url.absoluteString
        }
    }
    @State private var remove = false
    @State private var busy = false

    init(model: AppModel, store: LocalXrayStore, onChange: @escaping () -> Void,
         snapshot: LocalXrayStore.Snapshot, showingEntries: Bool = false,
         draftURL: String? = nil, issue: String? = nil, refreshNotice: RefreshNotice? = nil,
         initialDownloadVisible: Bool = false, refreshError: String? = nil,
         showingIntervals: Bool = false, startsRefreshing: Bool = false) {
        self.model = model
        self.store = store
        self.onChange = onChange
        self.initialDownloadVisible = initialDownloadVisible
        _snapshot = State(initialValue: snapshot)
        _showingEntries = State(initialValue: showingEntries)
        _editedURL = State(initialValue: draftURL ?? snapshot.subscription?.url.absoluteString ?? "")
        _editingURL = State(initialValue: draftURL != nil)
        _showingIntervals = State(initialValue: showingIntervals)
        _issue = State(initialValue: issue)
        _refreshNotice = State(initialValue: refreshNotice)
        _refreshError = State(initialValue: refreshError)
        _startsRefreshing = State(initialValue: startsRefreshing)
    }

    static func rejectionMessage(for code: String) -> String {
        switch code {
        case "entry_invalid": "Invalid Xray profile configuration."
        case "source_limit_exceeded": "Xray profile exceeds the 64 KiB import limit."
        case "unsupported_xray_feature": "The profile uses an unsupported Xray outbound protocol."
        default: "Profile unavailable"
        }
    }

    private var savedURL: String { snapshot.subscription?.url.absoluteString ?? "" }
    private var hasURLEdit: Bool { editedURL != savedURL }

    private func clearRefreshResult() {
        refreshNotice = nil
        refreshError = nil
    }

    private var showingTransfer: Bool { transfer != nil || initialDownloadVisible }

    var body: some View {
        VStack(spacing: 0) {
            SubscriptionDialogHeader(title: LocalXrayView.displayName(snapshot.name))
            content
                .padding(16)
        }
        .buttonStyle(SubscriptionOutlineButtonStyle())
        .frame(minWidth: 480, alignment: .topLeading)
        .overlay {
            if showingTransfer {
                SubscriptionTransferStatus(model: model, received: phase.progress.received, total: phase.progress.total,
                                           consent: consent, title: phase.title,
                                           cancel: { transfer?.cancel() })
                    .background(AppPalette.surface(colorScheme))
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AppPalette.border(colorScheme)))
                    .shadow(radius: 8)
            }
        }
        .onAppear {
            if startsRefreshing {
                startsRefreshing = false
                refresh()
            }
        }
        .onChange(of: editingURL) { _, editing in
            focus = editing ? .url : .editURL
        }
        .onChange(of: model.subscriptionController.successfulRefreshes[snapshot.id]) { _, success in
            if success != nil { refreshError = nil }
        }
        .task(id: model.subscriptionController.revision) {
            guard transfer == nil, !busy,
                  let latest = try? await store.load(snapshot.id, inspect: LocalXrayCatalog.inspect),
                  !Task.isCancelled, transfer == nil, !busy else { return }
            let previousURL = snapshot.subscription?.url.absoluteString
            applyUpdatedSnapshot(latest)
            if previousURL != latest.subscription?.url.absoluteString {
                clearRefreshResult()
                if editedURL == previousURL { editedURL = savedURL }
            }
        }
        .onDisappear { transfer?.cancel(); consent.resolve(false) }
        .sheet(isPresented: $remove) {
            VStack(spacing: 0) {
                SubscriptionDialogHeader(title: model.t("Remove subscription?"))
                VStack(alignment: .leading, spacing: 14) {
                    Text(String(format: model.t("Remove subscription “%@” from this app?"),
                                LocalXrayView.displayName(snapshot.name)))
                    HStack {
                        Spacer()
                        Button(model.t("Remove"), role: .destructive) {
                            remove = false
                            perform(publish: false) {
                                try await model.subscriptionController.remove(snapshot, in: store)
                                dismiss()
                            }
                        }
                        Button(model.t("Cancel"), role: .cancel) { remove = false }
                            .keyboardShortcut(.cancelAction)
                            .focused($focus, equals: .removeCancel)
                    }
                }
                .padding(16)
            }
            .buttonStyle(SubscriptionOutlineButtonStyle())
            .defaultFocus($focus, .removeCancel)
            .frame(width: 336)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            Group {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.t("HTTPS subscription")).font(.subheadline).foregroundStyle(.secondary)
                }
                if !showingEntries {
                    if editingURL {
                        Text(model.t("Subscription URL"))
                        TextField(model.t("Subscription URL"), text: $editedURL)
                            .labelsHidden()
                            .focused($focus, equals: .url)
                            .onChange(of: editedURL) { clearRefreshResult() }
                        if let issue { SubscriptionMessage(text: issue, warning: true) }
                        HStack {
                            Button(model.t("Save URL")) {
                                perform {
                                    guard let url = URL(string: editedURL) else { throw SubscriptionFailure.invalidURL }
                                    snapshot = try await store.changeSubscriptionURL(to: url, in: snapshot, at: Date())
                                    closeURLEdit()
                                }
                            }
                            .disabled(!hasURLEdit)
                            Button(model.t("Cancel URL edit")) { closeURLEdit() }
                                .keyboardShortcut(.cancelAction)
                        }
                    } else {
                        Button(model.t("Edit subscription URL")) {
                            editedURL = savedURL
                            issue = nil
                            editingURL = true
                        }
                        .focused($focus, equals: .editURL)
                        if let issue { SubscriptionMessage(text: issue, warning: true) }
                    }
                    intervalControl
                    if snapshot.subscription?.schedule.needsReview == true {
                        Text(model.t("Manual refresh required")).foregroundStyle(.secondary)
                    }
                    Button(model.t("Open list")) {
                        showingIntervals = false
                        showingEntries = true
                        if let index = snapshot.source.selection?.index {
                            focus = .entry(index)
                        } else {
                            focus = .listBack
                        }
                    }
                    .focused($focus, equals: .openList)
                    .disabled(editingURL)
                    if let index = snapshot.source.selection?.index {
                        LabeledContent(model.t("Selected profile"), value: LocalXrayView.displayName(snapshot.source.entries[index].suggestedName))
                    }
                } else {
                    Button(model.t("Back")) {
                        showingEntries = false
                        focus = .openList
                    }
                    .focused($focus, equals: .listBack)
                    .keyboardShortcut(.cancelAction)
                    if let issue { SubscriptionMessage(text: issue, warning: true) }
                    if snapshot.source.entries.count <= 4 {
                        entryRows
                    } else {
                        ScrollView { entryRows }.frame(maxHeight: 220)
                    }
                }
                HStack {
                    Button(model.t("Update now")) { refresh() }
                        .disabled(hasURLEdit)
                    Button(model.t("Clone")) {
                        perform { _ = try await store.clone(snapshot, name: LocalXrayView.displayName(snapshot.name) + " " + model.t("Copy")) }
                    }
                    Button(model.t("Remove"), role: .destructive) { remove = true }
                    Spacer()
                    Button(model.t("Done")) { dismiss() }
                }
            }
            .disabled(busy || showingTransfer)
            if selectionLost, snapshot.source.selection == nil {
                SubscriptionMessage(text: model.t("The previously selected profile is no longer available. Choose a profile."),
                                    warning: true)
            }
            if let refreshError, !hasURLEdit, !showingTransfer {
                HStack {
                    SubscriptionMessage(text: refreshError, warning: true)
                    Spacer()
                    Button(model.t("Retry")) { refresh() }.disabled(busy)
                    Button(model.t("OK")) { self.refreshError = nil }
                }
            } else if let refreshNotice, refreshNotice.matches(snapshot, draft: editedURL), !showingTransfer {
                HStack {
                    SubscriptionMessage(text: model.t(refreshNotice.message))
                    Spacer()
                    Button(model.t("OK")) { self.refreshNotice = nil }
                }
            }
        }
    }

    private var entryRows: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(snapshot.source.entries.indices, id: \.self) { index in
                let entry = snapshot.source.entries[index]
                Button {
                    perform {
                        snapshot = try await store.select(index, in: snapshot)
                        selectionLost = false
                    }
                } label: {
                    Label(LocalXrayView.displayName(entry.suggestedName), systemImage:
                          snapshot.source.selection?.index == index ? "checkmark.circle.fill" : "circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                }
                .focused($focus, equals: .entry(index))
                .disabled(entry.rejectionCode != nil)
                if let code = entry.rejectionCode {
                    Text(model.t(Self.rejectionMessage(for: code))).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var intervalControl: some View {
        let interval = snapshot.subscription?.schedule.interval ?? .manual
        return VStack(alignment: .leading, spacing: 6) {
            Text(model.t("Refresh interval"))
            Button {
                showingIntervals.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text(model.t(intervalTitle(interval))).frame(minWidth: 112, alignment: .leading)
                    Image(systemName: showingIntervals ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(model.t("Refresh interval"))
            .accessibilityValue(model.t(intervalTitle(interval)))
            .focused($focus, equals: .interval)
            if showingIntervals {
                ForEach(SubscriptionSchedule.Interval.allCases, id: \.self) { option in
                    Button {
                        if option != interval {
                            perform { snapshot = try await store.changeInterval(option, in: snapshot, at: Date()) }
                        }
                        showingIntervals = false
                        focus = .interval
                    } label: {
                        Label(model.t(intervalTitle(option)), systemImage: option == interval ? "checkmark.circle.fill" : "circle")
                    }
                }
            }
            Text(model.t("Automatic refresh runs in the background while Desktop is open."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func intervalTitle(_ interval: SubscriptionSchedule.Interval) -> String {
        switch interval {
        case .manual: "Manually"
        case .hourly: "Every hour"
        case .sixHours: "Every 6 hours"
        case .daily: "Every 24 hours"
        }
    }

    private func closeURLEdit() {
        editedURL = savedURL
        editingURL = false
        issue = nil
        clearRefreshResult()
    }

    private func perform(publish: Bool = true, _ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                try await action()
                if publish { await model.subscriptionController.catalogueChanged(in: store) }
                onChange()
            }
            catch { issue = model.t(SubscriptionController.message(for: error)) }
        }
    }

    private func applyUpdatedSnapshot(_ latest: LocalXrayStore.Snapshot) {
        if latest.source.selection != nil {
            selectionLost = false
        } else if snapshot.source.selection != nil {
            selectionLost = true
        }
        snapshot = latest
    }

    private func refresh() {
        guard let confirmed = snapshot.subscription?.url else { return }
        guard !hasURLEdit, transfer == nil else { return }
        phase = .downloading(received: 0, total: nil)
        issue = nil
        clearRefreshResult()
        let currentConsent = SubscriptionConsent()
        consent = currentConsent
        let previousVersion = snapshot.source.version
        transfer = Task {
            defer { transfer = nil }
            do {
                let latest = try await model.subscriptionController.refresh(snapshot, store: store,
                                                                          confirmedURL: confirmed, approve: currentConsent.ask,
                                                                          validating: { phase = .validating }) {
                    phase = .downloading(received: $0, total: $1)
                }
                guard !Task.isCancelled, editedURL == confirmed.absoluteString,
                      latest.subscription?.url.absoluteString == confirmed.absoluteString else { return }
                applyUpdatedSnapshot(latest)
                refreshNotice = RefreshNotice(url: confirmed, version: latest.source.version,
                                              message: latest.source.version == previousVersion
                                                ? "The subscription is up to date." : "Subscription updated.")
                onChange()
            } catch is CancellationError {
                return
            } catch SubscriptionFailure.cancelled {
                return
            } catch {
                if !Task.isCancelled, editedURL == confirmed.absoluteString {
                    refreshError = model.t(SubscriptionController.message(for: error))
                }
            }
        }
    }
}
