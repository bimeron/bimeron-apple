import BimeronGeoData
import BimeronModel
import SwiftUI

struct RoutingSection: View {
    @Binding var document: ConfigDocument
    let wireGuard: Bool
    let allowedIPs: String?
    var catalog: (GeoDataKind) -> [GeoGroup] = { GeoSuggestedCatalog.groups(for: $0) }
    var installed: (GeoDataKind) -> Set<String>? = { _ in nil }
    var openDatabases: (() -> Void)? = nil
    let t: (String) -> String
    @State var showsRuleHelp = false

    @State private var showingDatabases = false
    @State private var selection: Int?
    @State private var removal: RoutingRowDraft?
    @State private var showingPrefixes = false
    @State private var showingLimits = false
    @State private var edit: RoutingRowDraft?

    private var mode: AllowedIPsMode? { try? document.allowedIPsMode() }
    private var rawIssue: String? { document.formEditingIssue }
    private var canEdit: Bool { rawIssue == nil && (!wireGuard || mode?.usesRules == true) }
    private var peerPrefixes: RoutingPeerPrefixes { RoutingPeerPrefixes(allowedIPs) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if wireGuard { wireGuardPolicy }
            if let rawIssue {
                RoutingUnavailableNotice(reason: rawIssue, t: t)
            }
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { defaultActionPicker; lanBypassButton }
                    VStack(alignment: .leading) { defaultActionPicker; lanBypassButton }
                }
                Table(rawIssue == nil ? document.rules : [], selection: $selection) {
                    TableColumn(t("On")) { row in
                        Image(systemName: row.enabled ? "checkmark.square" : "square")
                            .accessibilityLabel(t(row.enabled ? "Enabled" : "Disabled"))
                    }.width(48)
                    TableColumn(t("Type")) { row in Text(t(RoutingMatcherChoice(rawValue: row.type)?.title ?? row.type)) }
                        .width(min: 112, ideal: 158)
                    TableColumn(t("Destination")) { row in Text(row.destination).help(row.destination) }
                        .width(min: 160, ideal: 275)
                    TableColumn(t("Action")) { row in
                        Text(t(RouteAction(rawValue: row.action)?.routingTitle ?? row.action))
                    }.width(min: 100, ideal: 125)
                }
                .tableStyle(.bordered)
                .alternatingRowBackgrounds(.disabled)
                .frame(minHeight: 132)
                .overlay {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25))
                        .allowsHitTesting(false)
                }
                HStack(spacing: 6) {
                    Button(t("Add")) {
                        edit = RoutingRowDraft(original: document, rule: RoutingRule(id: document.rules.count), isNew: true)
                    }
                    Button(t("Edit")) {
                        guard let row = selected else { return }
                        edit = RoutingRowDraft(original: document, rule: row)
                    }.disabled(selected == nil)
                    Button(t("Remove")) {
                        if let selected { removal = RoutingRowDraft(original: document, rule: selected) }
                    }.disabled(selected == nil)
                    Button(t("Move up")) { move(-1) }.disabled((selection ?? 0) <= 0)
                    Button(t("Move down")) { move(1) }.disabled(selected == nil || selection == document.rules.count - 1)
                }
            }.disabled(!canEdit)
            DisclosureGroup(t("How rules are applied"), isExpanded: $showsRuleHelp) {
                VStack(alignment: .leading, spacing: 4) {
                    if rawIssue != nil {
                        Text(t("The form cannot determine the rule order or default action until Raw is corrected."))
                    } else if wireGuard && mode == .only {
                        Text(t("Only AllowedIPs determine which destinations use the tunnel. Saved rules are inactive."))
                    } else {
                        Text(t("Rules are applied from top to bottom: first match wins."))
                        Text(t("When no rule matches, the default action applies."))
                    }
                    if rawIssue == nil {
                        Text(t("New local-network bypass rules are inserted first. Imported rules keep their relative order."))
                        Text(t("Edited IP literals use /32 or /128."))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption)
            HStack(spacing: 6) {
                Button { showingLimits = true } label: {
                    Text(t("Routing limits")).frame(maxWidth: .infinity)
                }
                if !wireGuard {
                    Button {
                        if let openDatabases { openDatabases() }
                        else { showingDatabases = true }
                    } label: {
                        Text(t("Manage databases")).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .buttonStyle(RoutingOutlineButtonStyle())
        .sheet(isPresented: $showingLimits) {
            RoutingLimitsView(wireGuard: wireGuard, t: t)
        }
        .sheet(isPresented: $showingDatabases) {
            VStack(alignment: .trailing) {
                GeoDatabaseSettings(translate: t)
                Button(t("Done")) { showingDatabases = false }
            }
            .padding()
            .buttonStyle(RoutingOutlineButtonStyle())
            .frame(minWidth: 560, minHeight: 360)
        }
        .sheet(item: $edit) { draft in
            RoutingRowEditor(draft: draft, wireGuard: wireGuard, catalog: catalog, installed: installed, t: t) { row in
                guard canEdit, draft.apply(row, to: &document) else { return }
                selection = row.id
            }
        }
        .confirmationDialog(t("Remove routing rule?"), isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible) {
            Button(t("Remove"), role: .destructive) {
                guard canEdit, let removal, document == removal.original else { return }
                document.removeRule(removal.rule.id)
                selection = nil
            }
            Button(t("Cancel"), role: .cancel) {}
        }
    }

    private var defaultActionPicker: some View {
        Picker(t("Default action"), selection: Binding(
            get: { document.value("Routing", "Default") ?? "proxy" },
            set: { if canEdit { document.set("Routing", "Default", $0) } }
        )) { actions }
    }

    private var lanBypassButton: some View {
        Button(t("Bypass the VPN for local networks")) {
            guard canEdit else { return }
            document.insertLANBypass()
            selection = 0
        }.disabled(document.startsWithLANBypass)
    }

    private var wireGuardPolicy: some View {
        VStack(alignment: .leading) {
            Picker(t("AllowedIPs priority"), selection: Binding(
                get: { mode?.rawValue ?? "" },
                set: { if rawIssue == nil, let mode = AllowedIPsMode(rawValue: $0) { document.setAllowedIPsMode(mode) } }
            )) {
                if mode == nil { Text(t("Invalid AllowedIPs policy")).tag("") }
                Text(t("Direct outside AllowedIPs")).tag("direct")
                Text(t("Block outside AllowedIPs")).tag("block")
                Text(t("Ignore AllowedIPs")).tag("ignore")
                Text(t("AllowedIPs only")).tag("only")
            }.disabled(document.formEditingIssue != nil)
            switch peerPrefixes {
            case .available(let prefixes) where prefixes.count > 4:
                HStack {
                    Text(t("AllowedIPs networks") + ": \(prefixes.count)")
                    Button(t("Show all AllowedIPs")) { showingPrefixes = true }
                }
            case .available(let prefixes):
                Text("AllowedIPs: " + prefixes.joined(separator: ", ")).textSelection(.enabled)
            case .unset:
                Text(t("AllowedIPs not set")).foregroundStyle(.secondary)
                Text(t("Set AllowedIPs in the WireGuard profile before connecting.")).font(.caption)
            case .empty:
                Text(t("AllowedIPs is empty")).foregroundStyle(.secondary)
            case .invalid:
                Text(t("Invalid AllowedIPs prefixes")).foregroundStyle(.secondary)
            }
            if let mode, !peerPrefixes.values.isEmpty {
                Text(t(mode.routingExplanation)).font(.caption)
                if !peerPrefixes.values.isEmpty && !peerPrefixes.hasBothDefaultRoutes
                    && (mode == .direct || mode == .only) {
                    Text(t("Traffic outside AllowedIPs can go directly. With IPv4-only coverage, this fallback blocks IPv6."))
                        .font(.caption)
                }
                if peerPrefixes.hasBothDefaultRoutes && mode.usesRules {
                    Text(t("AllowedIPs covers all addresses, so the first three options behave the same."))
                        .font(.caption)
                }
            }
        }
        .sheet(isPresented: $showingPrefixes) {
            RoutingPrefixListView(prefixes: peerPrefixes.values, t: t)
        }
    }

    private var selected: RoutingRule? { document.rules.first { $0.id == selection } }

    private func move(_ offset: Int) {
        guard canEdit, let selected else { return }
        let target = selected.id + offset
        guard document.rules.indices.contains(target) else { return }
        document.moveRule(selected.id, by: offset)
        selection = target
    }

    private var actions: some View {
        ForEach(RouteAction.allCases, id: \.rawValue) { action in
            Text(t(action.routingTitle)).tag(action.rawValue)
        }
    }
}

struct RoutingLimitsView: View {
    let wireGuard: Bool
    let t: (String) -> String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text(t("Routing limits"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.055))
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t("VPN domain rules depend on Core-observed DNS. DoH, cached DNS and direct IP connections may not match them."))
                        if !wireGuard {
                            Text(t("SOCKS GeoIP uses known IPs without local DNS lookup."))
                        }
                        Text(t("Disabled IPv6 takes precedence. Tunnel traffic needs an interface address of the same family."))
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button(t("Close")) { dismiss() }
                    .buttonStyle(RoutingOutlineButtonStyle())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(12)
        }
        .frame(width: 440)
    }
}

struct RoutingUnavailableNotice: View {
    let reason: String
    let t: (String) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(t("Routing rules unavailable"), systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(t(reason)).font(.caption)
            Text(t("Correct the configuration in Raw to edit routing rules.")).font(.caption)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct RoutingPrefixListView: View {
    let prefixes: [String]
    let t: (String) -> String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            Text(t("All AllowedIPs networks")).font(.headline).accessibilityAddTraits(.isHeader)
            List(Array(prefixes.enumerated()), id: \.offset) { _, prefix in
                Text(prefix).textSelection(.enabled)
            }
            Button(t("Close")) { dismiss() }.buttonStyle(RoutingOutlineButtonStyle())
        }
        .padding()
        .frame(minWidth: 350, minHeight: 300)
    }
}

extension RouteAction {
    var routingTitle: String {
        switch self {
        case .proxy: "Via VPN"
        case .direct: "Direct"
        case .block: "Block"
        }
    }
}

extension AllowedIPsMode {
    var routingExplanation: String {
        switch self {
        case .direct: "Rules decide first. Traffic selected for the tunnel goes directly outside AllowedIPs."
        case .block: "Rules decide first. Traffic selected for the tunnel is blocked outside AllowedIPs."
        case .ignore: "Rules decide first. Traffic selected for the tunnel ignores AllowedIPs."
        case .only: "Only AllowedIPs determine which destinations use the tunnel. Saved rules are inactive."
        }
    }
}

enum RoutingPeerPrefixes: Equatable {
    case unset, empty, invalid, available([String])

    init(_ raw: String?) {
        guard let raw else { self = .unset; return }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { self = .empty; return }
        guard let normalized = try? RoutingRule.editedPrefixes(raw) else { self = .invalid; return }
        self = .available(normalized.components(separatedBy: ", "))
    }

    var values: [String] {
        if case .available(let prefixes) = self { return prefixes }
        return []
    }

    var hasBothDefaultRoutes: Bool {
        // The list is validated on entry. A zero-length prefix covers its entire address family.
        let defaultRoutes = values.filter { prefix in
            guard let slash = prefix.lastIndex(of: "/") else { return false }
            return Int(prefix[prefix.index(after: slash)...]) == 0
        }
        return defaultRoutes.contains { !$0.contains(":") } && defaultRoutes.contains { $0.contains(":") }
    }
}

enum RoutingMatcherChoice: String, CaseIterable {
    case cidr = "CIDR"
    case domain = "Domain"
    case geoIP = "GeoIP"
    case geoSite = "GeoSite"

    var title: String {
        switch self {
        case .cidr: "IP / CIDR"
        case .domain: "Domain"
        case .geoIP: "Countries (GeoIP)"
        case .geoSite: "Sites (GeoSite)"
        }
    }

    func isAvailable(wireGuard: Bool) -> Bool {
        !wireGuard || self == .cidr || self == .domain
    }
}

struct RoutingRowDraft: Identifiable {
    let id = UUID()
    let original: ConfigDocument
    var rule: RoutingRule
    var isNew = false

    mutating func selectType(_ type: String, wireGuard: Bool) {
        guard type != rule.type, let choice = RoutingMatcherChoice(rawValue: type),
              choice.isAvailable(wireGuard: wireGuard) else { return }
        rule.type = type
        rule.destination = ""
    }

    mutating func selectAction(_ action: String) {
        guard RouteAction(rawValue: action) != nil else { return }
        rule.action = action
    }

    func validatedRule(wireGuard: Bool) -> RoutingRule? {
        guard rule.isSupported(wireGuard: wireGuard) else { return nil }
        var candidate = rule
        if !isNew, let previous = original.rules.first(where: { $0.id == rule.id }),
           previous.type == rule.type, previous.destination == rule.destination {
            return candidate
        }
        guard let normalized = try? rule.validatedDestination() else { return nil }
        candidate.destination = normalized
        return candidate
    }

    @discardableResult
    func apply(_ candidate: RoutingRule, to document: inout ConfigDocument) -> Bool {
        guard document == original, candidate.id == rule.id, document.formEditingIssue == nil else { return false }
        if isNew {
            guard candidate.id == document.rules.count else { return false }
            document.addRule()
        } else {
            guard document.rules.indices.contains(candidate.id) else { return false }
        }
        document.updateRule(candidate)
        return true
    }
}
