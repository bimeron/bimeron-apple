import BimeronGeoData
import SwiftUI

struct GeoGroupFilters {
    var topic: String? = nil
    var topicsExpanded = true
    var search = ""
    var selectedOnly = false

    mutating func changeKind(from previous: GeoDataKind, to current: GeoDataKind) {
        if previous != current { self = Self(topicsExpanded: current == .geosite) }
    }
}

struct GeoCatalogRecheckKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Bool) async -> Void)? = nil
}

extension EnvironmentValues {
    var recheckGeoCatalog: (@MainActor @Sendable (Bool) async -> Void)? {
        get { self[GeoCatalogRecheckKey.self] }
        set { self[GeoCatalogRecheckKey.self] = newValue }
    }
}

struct GeoGroupConfirmation {
    let id = UUID()
    let draft: GeoSelectionDraft

    func accepted(current: GeoSelection, activeID: UUID?) -> GeoSelection? {
        guard activeID == id else { return nil }
        return draft.confirmed(against: current)
    }
}

struct GeoGroupPicker: View {
    @Binding var selection: GeoSelection
    let catalog: [GeoGroup]
    let installed: Set<String>?
    var t: (String) -> String = { $0 }
    @State private var draft: GeoSelectionDraft?
    @State private var rechecking = false
    @State private var confirmation: GeoGroupConfirmation?
    @Environment(\.recheckGeoCatalog) private var recheck

    var body: some View {
        let preview = selection.rows(catalog: catalog, installed: installed, selectedOnly: true)
        VStack(alignment: .leading, spacing: 8) {
            Text(t(selection.kind == .geoip ? "Countries" : "Site groups")).font(.headline).accessibilityAddTraits(.isHeader)
            if installed == nil {
                Text(t("Suggested IDs for drafting. No database catalog has been verified."))
                    .foregroundStyle(.secondary)
            }
            if !preview.isEmpty {
                ViewThatFits(in: .vertical) {
                    previewRows(preview).fixedSize(horizontal: false, vertical: true)
                    ScrollView { previewRows(preview) }
                }
                .frame(maxHeight: 120)
            }
            Button(t("Choose groups…")) {
                let initial = selection
                rechecking = true
                Task {
                    defer { rechecking = false }
                    await recheck?(true)
                    guard selection == initial else { return }
                    draft = GeoSelectionDraft(selection)
                }
            }
            .buttonStyle(RoutingOutlineButtonStyle())
            .disabled(rechecking)
        }
        .sheet(isPresented: Binding(get: { draft != nil }, set: { if !$0 { closePicker() } })) {
            if let original = draft?.original {
                VStack(alignment: .trailing) {
                    GeoGroupEditor(selection: Binding(
                        get: { draft?.selection ?? original },
                        set: { draft?.selection = $0 }
                    ), catalog: catalog, installed: installed, t: t)
                    .disabled(confirmation != nil)
                    Divider()
                    HStack(spacing: 8) {
                        Button(t("Cancel"), role: .cancel, action: closePicker).keyboardShortcut(.cancelAction)
                        Button(t("OK")) {
                            guard confirmation == nil, let draft else { return }
                            confirmation = GeoGroupConfirmation(draft: draft)
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(confirmation != nil)
                    }
                    .buttonStyle(RoutingOutlineButtonStyle())
                    .padding([.horizontal, .bottom])
                }
                .frame(minWidth: original.kind == .geoip ? 451 : 680, minHeight: 420)
                .task(id: confirmation?.id) {
                    guard let pending = confirmation else { return }
                    await recheck?(false)
                    guard !Task.isCancelled, confirmation?.id == pending.id else { return }
                    guard let accepted = pending.accepted(current: selection, activeID: confirmation?.id) else {
                        closePicker()
                        return
                    }
                    selection = accepted
                    closePicker()
                }
            }
        }
        .onChange(of: selection.kind) { _, _ in closePicker() }
    }

    private func closePicker() {
        confirmation = nil
        draft = nil
    }

    private func previewRows(_ rows: [(GeoGroup, GeoSelection.Availability)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.0.id) { group, status in
                HStack {
                    Text(t(group.name))
                    if group.name != group.id { Text(group.id).foregroundStyle(.secondary) }
                    if status == .missing { Text(t("Missing from database")).foregroundStyle(.secondary) }
                    if status == .unknown { Text(t("Unverified")).foregroundStyle(.secondary) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GeoGroupEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: GeoSelection
    let catalog: [GeoGroup]
    let installed: Set<String>?
    let t: (String) -> String
    @State private var filters: GeoGroupFilters

    init(selection: Binding<GeoSelection>, catalog: [GeoGroup], installed: Set<String>?,
         topic: String? = nil, search: String = "", selectedOnly: Bool = false, topicsExpanded: Bool = true,
         t: @escaping (String) -> String = { $0 }) {
        _selection = selection
        self.catalog = catalog
        self.installed = installed
        self.t = t
        _filters = State(initialValue: GeoGroupFilters(topic: topic, topicsExpanded: topicsExpanded,
                                                      search: search, selectedOnly: selectedOnly))
    }

    var body: some View {
        let query = filters.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeTopic = selection.kind == .geosite ? filters.topic : nil
        let rows = selection.rows(catalog: catalog, installed: installed, topic: query.isEmpty ? activeTopic : nil,
                                  selectedOnly: filters.selectedOnly).filter { group, _ in
            query.isEmpty || group.name.localizedCaseInsensitiveContains(query)
                || group.id.localizedCaseInsensitiveContains(query)
                || t(group.name).localizedCaseInsensitiveContains(query)
        }
        VStack(alignment: .leading, spacing: 10) {
            Text(t(selection.kind == .geoip ? "Countries" : "Site groups")).font(.headline).accessibilityAddTraits(.isHeader)
            if installed == nil {
                Text(t("Suggested IDs for drafting. No database catalog has been verified.")).foregroundStyle(.secondary)
            }
            HStack {
                TextField(t(filters.selectedOnly ? "Search selected names or IDs" : "Search all topics by name or ID"),
                          text: $filters.search)
                    .textFieldStyle(.roundedBorder)
                if !query.isEmpty {
                    Button { filters.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(t("Clear search"))
                }
            }
            HStack {
                if selection.kind == .geosite {
                    Button {
                        filters.topicsExpanded.toggle()
                    } label: {
                        Label(filters.topic.map(t) ?? t("All topics"), systemImage: filters.topicsExpanded ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(RoutingOutlineButtonStyle())
                    .disabled(filters.selectedOnly || !query.isEmpty)
                    .accessibilityLabel(t("Topic"))
                }
                Toggle(t("Selected only") + " (\(selection.selected.count))", isOn: $filters.selectedOnly)
            }
            HStack(alignment: .top, spacing: 12) {
                if selection.kind == .geosite && filters.topicsExpanded {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            topicButton(nil)
                            ForEach(GeoGroup.topics(in: catalog), id: \.self) { topicButton($0) }
                        }
                    }
                    .frame(width: 174)
                    .disabled(filters.selectedOnly || !query.isEmpty)
                    Divider()
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(rows, id: \.0.id) { group, status in
                            Toggle(isOn: membership(group.id)) {
                                HStack {
                                    Text(t(group.name))
                                    if group.name != group.id { Text(group.id).foregroundStyle(.secondary) }
                                    Spacer()
                                    switch status {
                                    case .unknown: Text(t("Unverified"))
                                    case .missing: Text(t("Missing from database"))
                                    case .available: Text(t("Available in database")).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25))
                        .allowsHitTesting(false)
                }
                .overlay {
                    if rows.isEmpty {
                        if filters.selectedOnly && selection.selected.isEmpty { Text(t("No groups selected")) }
                        else if filters.selectedOnly { Text(t("No matching selected groups")) }
                        else if query.isEmpty { Text(t("No groups available")) }
                        else { Text(t("No matching groups")) }
                    }
                }
            }
            Text(t("A match in any selected group applies this rule.")).foregroundStyle(.secondary)
        }
        .padding()
        .onChange(of: selection.kind) { previous, current in
            filters.changeKind(from: previous, to: current)
        }
    }

    private func topicButton(_ topic: String?) -> some View {
        let isSelected = filters.topic == topic
        return Button {
            filters.topic = topic
        } label: {
            Text(topic.map(t) ?? t("All topics"))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(isSelected ? Color.accentColor.opacity(0.13) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func membership(_ id: String) -> Binding<Bool> {
        Binding(get: { selection.contains(id) }, set: { selection.setMembership(id, enabled: $0) })
    }
}
