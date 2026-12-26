import BimeronModel
import SwiftUI

struct SubscriptionGroupRow: Identifiable {
    let id: UUID
    let name: String
    let selectedName: String?
    let reason: String?
    let canOpen: Bool

    static func load(from store: LocalXrayStore) async throws -> [Self] {
        let sources = try await store.rows().filter(\.isSubscription)
        var rows: [Self] = []
        for source in sources {
            try Task.checkCancellation()
            let name = LocalXrayView.displayName(source.name)
            guard let snapshot = try? await store.load(source.id, inspect: LocalXrayCatalog.inspect) else {
                rows.append(Self(id: source.id, name: name, selectedName: nil,
                                 reason: "Could not read subscription.", canOpen: false))
                continue
            }
            let selection = snapshot.source.selection.map {
                LocalXrayView.displayName(snapshot.source.entries[$0.index].suggestedName)
            }
            let usable = snapshot.source.entries.contains { $0.rejectionCode == nil }
            let reason = usable ? nil : "No usable profiles in this subscription."
            rows.append(Self(id: source.id, name: name, selectedName: selection, reason: reason, canOpen: true))
        }
        try Task.checkCancellation()
        return rows
    }
}

struct SubscriptionGroupsView: View {
    let model: AppModel
    let rows: [SubscriptionGroupRow]
    let loadFailed: Bool
    let open: (UUID) -> Void
    var inline = false
    var groupID: Binding<UUID?>? = nil
    var refresh: ((UUID) -> Void)? = nil
    var selectedSource: Binding<UUID?>? = nil
    var savingChanged: (UUID, Bool) -> Void = { _, _ in }
    @State private var returningTo: UUID?
    @FocusState private var focused: UUID?

    var body: some View {
        Group {
            if let id = groupID?.wrappedValue {
                SubscriptionGroupContents(model: model, sourceID: id, savingChanged: savingChanged) {
                    groupID?.wrappedValue = nil
                }
                .id(id)
            } else {
                if loadFailed {
                    SubscriptionMessage(text: model.t("Could not read subscriptions."), warning: true)
                        .selectionDisabled()
                }
                ForEach(rows) { row in groupRow(row) }
            }
        }
        .onChange(of: groupID?.wrappedValue) { previous, current in
            if current == nil { focused = previous }
        }
        .onChange(of: selectedSource?.wrappedValue) { previous, current in
            guard groupID?.wrappedValue == nil else { return }
            if let current { focused = current }
            else if focused == previous { focused = nil }
        }
        .onChange(of: model.presentingXray) { _, presenting in
            if !presenting, let returningTo {
                focused = returningTo
                self.returningTo = nil
            }
        }
    }

    private func groupRow(_ row: SubscriptionGroupRow) -> some View {
        let mayOpen = row.canOpen && !model.presentingSheet && !model.quitting
        return HStack(spacing: 8) {
            Button {
                if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 {
                    showGroup(row)
                } else if let selectedSource {
                    selectedSource.wrappedValue = row.id
                    focused = row.id
                } else {
                    showGroup(row)
                }
            } label: {
                SourceListLabel(title: row.name,
                                subtitle: row.reason.map(model.t) ?? row.selectedName ?? model.t("Choose a profile"),
                                warning: row.reason != nil)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedSource?.wrappedValue == row.id ? .isSelected : [])
            .focused($focused, equals: row.id)
            .disabled(!mayOpen)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if mayOpen { showGroup(row) }
            })
            .onKeyPress(.rightArrow) {
                guard mayOpen else { return .ignored }
                showGroup(row)
                return .handled
            }
            .onKeyPress(.return) {
                guard mayOpen else { return .ignored }
                showGroup(row)
                return .handled
            }

            if selectedSource?.wrappedValue == row.id {
                HStack(spacing: 5) {
                    action("Open list", icon: "chevron.right") { showGroup(row) }
                    if let refresh { action("Refresh", icon: "arrow.clockwise") { openSheet(row, action: refresh) } }
                    action("Edit", icon: "pencil") { openSheet(row, action: open) }
                }
                .buttonStyle(.plain)
                .padding(.trailing, 18)
                .disabled(!mayOpen)
            }
        }
        .frame(height: 64)
        .listRowInsets(EdgeInsets())
        .listRowBackground(SourceListBackground(selected: selectedSource?.wrappedValue == row.id))
        .selectionDisabled()
        .contextMenu {
            Button(model.t("Open list")) { showGroup(row) }.disabled(!mayOpen)
            if let refresh {
                Button(model.t("Refresh")) { openSheet(row, action: refresh) }.disabled(!mayOpen)
            }
            Button(model.t("Edit")) { openSheet(row, action: open) }.disabled(!mayOpen)
        }
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            SourceListIcon(name: icon)
                .accessibilityLabel(model.t(title))
        }
        .help(model.t(title))
    }

    private func showGroup(_ row: SubscriptionGroupRow) {
        selectedSource?.wrappedValue = row.id
        if let groupID {
            groupID.wrappedValue = row.id
        } else {
            openSheet(row, action: open)
        }
    }

    private func openSheet(_ row: SubscriptionGroupRow, action: (UUID) -> Void) {
        selectedSource?.wrappedValue = row.id
        returningTo = row.id
        action(row.id)
    }
}

struct SubscriptionGroupContents: View {
    let model: AppModel
    let sourceID: UUID
    let savingChanged: (UUID, Bool) -> Void
    let back: () -> Void
    @State private var snapshot: LocalXrayStore.Snapshot?
    @State private var protocols: [String?] = []
    @State private var loadFailed = false
    @State private var message: String?
    @State private var saving = false
    @FocusState private var focusedEntry: Int?

    static func profileProtocols(in bytes: Data) -> [String?] {
        let objects = (try? LocalXrayCatalog.objects(bytes)) ?? []
        return objects.map { value in
            let object = value as? [String: Any]
            let outbounds = object?["outbounds"] as? [[String: Any]] ?? []
            let names = outbounds.compactMap { outbound -> String? in
                switch outbound["protocol"] as? String {
                case "vless": "VLESS"
                case "hysteria": "Hysteria"
                case "shadowsocks": "Shadowsocks"
                case "freedom": "Freedom"
                case "blackhole": "Blackhole"
                default: nil
                }
            }
            guard !names.isEmpty else { return nil }
            return Array(Set(names)).sorted().joined(separator: " + ")
        }
    }

    static func nextEntry(in usable: [Int], from current: Int, offset: Int) -> Int {
        guard let index = usable.firstIndex(of: current), usable.indices.contains(index + offset) else {
            return current
        }
        return usable[index + offset]
    }

    var body: some View {
        Group {
            if let snapshot {
                SourceListHeading(title: LocalXrayView.displayName(snapshot.name))
                if let message {
                    SubscriptionMessage(text: model.t(message), warning: true).selectionDisabled()
                }
                ForEach(snapshot.source.entries.indices, id: \.self) { index in
                    let entry = snapshot.source.entries[index]
                    let selected = snapshot.source.selection?.index == index
                    Button { select(index, in: snapshot) } label: {
                        let kind = protocols.indices.contains(index) ? protocols[index] : nil
                        let subtitle = entry.rejectionCode.map { model.t(SubscriptionView.rejectionMessage(for: $0)) }
                            ?? ((kind ?? model.t("Xray JSON")) + " · " + model.t("Start unavailable"))
                        SourceListLabel(title: LocalXrayView.displayName(entry.suggestedName),
                                        subtitle: subtitle, warning: entry.rejectionCode != nil)
                    }
                    .buttonStyle(.plain)
                    .focused($focusedEntry, equals: index)
                    .disabled(entry.rejectionCode != nil || model.presentingSheet || model.quitting)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(SourceListBackground(selected: selected))
                    .selectionDisabled()
                    .onKeyPress(.leftArrow) { goBack() }
                    .onKeyPress(.escape) { goBack() }
                    .onKeyPress(.upArrow) { move(from: index, offset: -1, in: snapshot) }
                    .onKeyPress(.downArrow) { move(from: index, offset: 1, in: snapshot) }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            } else if loadFailed {
                SubscriptionMessage(text: model.t("Could not read subscription."), warning: true).selectionDisabled()
            } else {
                ProgressView().selectionDisabled()
            }
        }
        .task(id: model.subscriptionController.revision) {
            do {
                let latest = try await model.xrayStore().load(sourceID, inspect: LocalXrayCatalog.inspect)
                guard !Task.isCancelled else { return }
                let needsFocus = snapshot == nil || snapshot?.source.selection != latest.source.selection
                protocols = Self.profileProtocols(in: latest.source.bytes)
                snapshot = latest
                loadFailed = false
                if needsFocus {
                    focusedEntry = latest.source.selection?.index ?? usableEntries(in: latest).first
                }
            } catch {
                guard !Task.isCancelled else { return }
                snapshot = nil
                loadFailed = true
            }
        }
    }

    private func usableEntries(in snapshot: LocalXrayStore.Snapshot) -> [Int] {
        snapshot.source.entries.indices.filter { snapshot.source.entries[$0].rejectionCode == nil }
    }

    private func goBack() -> KeyPress.Result {
        if !saving { back() }
        return .handled
    }

    private func move(from index: Int, offset: Int, in snapshot: LocalXrayStore.Snapshot) -> KeyPress.Result {
        if !saving {
            focusedEntry = Self.nextEntry(in: usableEntries(in: snapshot), from: index, offset: offset)
        }
        return .handled
    }

    private func select(_ index: Int, in snapshot: LocalXrayStore.Snapshot) {
        guard !saving else { return }
        saving = true
        savingChanged(sourceID, true)
        message = nil
        Task {
            defer {
                saving = false
                savingChanged(sourceID, false)
            }
            do {
                let store = try model.xrayStore()
                self.snapshot = try await store.select(index, in: snapshot)
                focusedEntry = index
                await model.subscriptionController.catalogueChanged(in: store)
            } catch {
                message = SubscriptionController.message(for: error)
            }
        }
    }
}
