import BimeronModel
import SwiftUI

struct LocalXrayGroupContents: View {
    struct EntryID: Hashable {
        let sourceID: UUID
        let index: Int
    }

    let store: LocalXrayStore
    let sourceID: UUID
    let translate: (String) -> String
    let back: () -> Void
    let changed: () -> Void
    var savingChanged: (UUID, Bool) -> Void = { _, _ in }
    var isCurrentGroup: (UUID) -> Bool = { _ in true }
    var focusEntry: (EntryID) -> Void = { _ in }
    @State private var snapshot: LocalXrayStore.Snapshot?
    @State private var issue: String?
    @State private var loading = true
    @State private var saving = false
    @FocusState private var focusedIndex: Int?

    var body: some View {
        Group {
            SourceListHeading(title: snapshot.map { LocalXrayView.displayName($0.name) } ?? translate("Xray sources"))
                .task(id: sourceID) { await reload() }
            if let snapshot, snapshot.id == sourceID {
                ForEach(snapshot.source.entries.indices, id: \.self) { index in
                    entryRow(index, in: snapshot)
                }
            } else if loading {
                ProgressView().selectionDisabled()
            }
            if let issue {
                Text(translate(issue)).foregroundStyle(.secondary).selectionDisabled()
            }
        }
    }

    private func entryRow(_ index: Int, in snapshot: LocalXrayStore.Snapshot) -> some View {
        let entry = snapshot.source.entries[index]
        let selected = snapshot.source.selection?.index == index
        return Button { select(index, in: snapshot) } label: {
            let subtitle = entry.rejectionCode.map { translate(LocalXrayView.diagnosticKey($0)) }
                ?? Self.modeLabel(entry, translate: translate)
            SourceListLabel(title: LocalXrayView.entryTitle(entry, at: index),
                            subtitle: subtitle, warning: entry.rejectionCode != nil)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowBackground(SourceListBackground(selected: selected))
        .selectionDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .focused($focusedIndex, equals: index)
        .id(EntryID(sourceID: sourceID, index: index))
        .disabled(entry.rejectionCode != nil)
        .onAppear {
            let first = snapshot.source.entries.firstIndex { $0.rejectionCode == nil }
            if focusedIndex == nil, index == (snapshot.source.selection?.index ?? first) {
                focusedIndex = index
            }
        }
        .onKeyPress(keys: [.return, .leftArrow, .upArrow, .downArrow], phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            guard !saving else { return .handled }
            switch press.key {
            case .return: select(index, in: snapshot)
            case .leftArrow: back()
            case .upArrow, .downArrow:
                if let next = Self.nextUsableIndex(in: snapshot.source, from: index, forward: press.key == .downArrow) {
                    focusEntry(EntryID(sourceID: sourceID, index: next))
                    focusedIndex = next
                }
            default: return .ignored
            }
            return .handled
        }
    }

    nonisolated static func modeLabel(_ entry: LocalXraySource.Entry, translate: (String) -> String) -> String {
        let protocols = entry.outboundProtocols.map { value in
            switch value {
            case "vless": "VLESS"
            case "hysteria": "Hysteria"
            case "shadowsocks": "Shadowsocks"
            case "freedom": translate("Direct")
            case "blackhole": translate("Block")
            default: translate("Xray JSON")
            }
        }
        return (protocols + [translate("Offline verification only")]).joined(separator: " · ")
    }

    nonisolated static func nextUsableIndex(in source: LocalXraySource, from index: Int, forward: Bool) -> Int? {
        let indices = source.entries.indices
        if forward { return indices.first { $0 > index && source.entries[$0].rejectionCode == nil } }
        return indices.last { $0 < index && source.entries[$0].rejectionCode == nil }
    }

    nonisolated static func load(_ id: UUID, from store: LocalXrayStore) async throws -> LocalXrayStore.Snapshot {
        let snapshot = try await store.load(id, inspect: LocalXrayCatalog.inspect)
        guard snapshot.subscription == nil, snapshot.source.isGroup else {
            throw LocalXraySource.Failure.wrongOrigin
        }
        return snapshot
    }

    private func reload() async {
        guard snapshot?.id != sourceID, !saving else { return }
        snapshot = nil
        issue = nil
        loading = true
        defer { if !Task.isCancelled, isCurrentGroup(sourceID) { loading = false } }
        do {
            let value = try await Self.load(sourceID, from: store)
            try Task.checkCancellation()
            guard isCurrentGroup(sourceID) else { return }
            snapshot = value
            if let index = value.source.selection?.index ?? value.source.entries.firstIndex(where: { $0.rejectionCode == nil }) {
                focusEntry(EntryID(sourceID: sourceID, index: index))
            }
        } catch is CancellationError {
            return
        } catch {
            if isCurrentGroup(sourceID) { issue = "Could not read the Xray source." }
        }
    }

    nonisolated static func saveChoice(_ index: Int, in current: LocalXrayStore.Snapshot,
                                      store: LocalXrayStore) async throws -> LocalXrayStore.Snapshot {
        let scoped = current.file?.startAccessingSecurityScopedResource() == true
        defer { if scoped { current.file?.stopAccessingSecurityScopedResource() } }
        return try await store.select(index, in: current)
    }

    private func select(_ index: Int, in current: LocalXrayStore.Snapshot) {
        guard !loading, !saving, isCurrentGroup(current.id), current.id == sourceID else { return }
        saving = true
        savingChanged(current.id, true)
        issue = nil
        Task {
            defer {
                saving = false
                savingChanged(current.id, false)
            }
            do {
                let saved = try await Self.saveChoice(index, in: current, store: store)
                guard isCurrentGroup(saved.id), saved.id == sourceID else { return }
                snapshot = saved
                changed()
            } catch LocalXraySource.Failure.stale {
                guard isCurrentGroup(current.id) else { return }
                let stillCurrent = (try? await store.isCurrent(current)) == true
                guard isCurrentGroup(current.id) else { return }
                issue = stillCurrent ? "The file changed. Reload it before saving."
                    : "The saved version changed. Reopen the group before saving."
            } catch {
                if isCurrentGroup(current.id) {
                    issue = "Could not save. Your preview is still open. The saved source was unchanged."
                }
            }
        }
    }
}
