import SwiftUI

struct NetworkInterfaceSnapshot {
    let owner: TunnelIdentity
    let name: String

    func confirmedName(for libraryID: UUID, ownership: VPNProfileOwnership) -> String? {
        guard ownership.libraryID == libraryID else { return nil }
        return confirmedName(activeOwner: ownership.identity)
    }

    func confirmedName(activeOwner: TunnelIdentity?) -> String? {
        guard owner == activeOwner, name.hasPrefix("utun") else { return nil }
        let suffix = name.utf8.dropFirst(4)
        guard !suffix.isEmpty, suffix.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return name
    }
}

struct NetworkSettingsForm: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var draft: NetworkDraft
    var actualInterface: String?
    @State private var dnsDraft: NetworkDraft?
    @State private var dnsPresentationID = UUID()
    var translate: (String) -> String = { $0 }

    var body: some View {
        let presentationID = dnsPresentationID
        let isCurrent = { dnsPresentationID == presentationID }
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                if draft.vpn {
                    networkRow(translate("Interface label")) {
                        TextField(translate("Interface label"), text: $draft.name)
                            .networkTextField()
                    }
                    networkRow(translate("System interface")) {
                        Text(Self.systemInterfaceValue(actualInterface, translate: translate))
                            .foregroundStyle(.secondary)
                    }
                    if draft.wireGuardFields == nil {
                        mtuField
                        dnsField
                    }
                    networkRow(translate("IPv6")) {
                        Picker(translate("IPv6"), selection: $draft.ipv6) {
                            Text(translate("Default")).tag("")
                            Text(translate("Enabled")).tag("enable")
                            Text(translate("Disabled")).tag("disable")
                        }
                        .networkPicker()
                    }
                    if draft.wireGuardFields != nil {
                        Text(translate("WireGuard document"))
                            .networkSectionHeading()
                            .padding(.top, 4)
                            .gridCellColumns(2)
                        dnsField
                        mtuField
                    }
                    switch draft.error {
                    case .name: warning("Remove control characters from the interface label.").gridCellColumns(2)
                    case .mtu: warning(draft.wireGuardFields == nil ? "Enter an MTU from 1280 to 1500." : "Check the WireGuard MTU.").gridCellColumns(2)
                    case .ipv6: warning("Choose an IPv6 mode.").gridCellColumns(2)
                    case .dns, .server, .bootstrap:
                        Button {
                            presentDNS()
                        } label: {
                            Label(translate("Review the DNS settings."), systemImage: "exclamationmark.circle")
                                .networkOutline()
                        }
                        .buttonStyle(.borderless)
                        .gridCellColumns(2)
                    default: EmptyView()
                    }
                } else {
                    networkRow(translate("Imported mode")) {
                        Text(draft.original.mode == "proxy" ? translate("Local SOCKS5") : draft.original.mode)
                    }
                    warning("This build supports packet VPN mode only.").gridCellColumns(2)
                }
                if let listener = draft.listener {
                    networkRow(translate("Local SOCKS5 listener")) { Text(listener) }
                }
                networkRow(translate("Kill Switch")) {
                    HStack(spacing: 8) {
                        Toggle(translate("Kill Switch"), isOn: .constant(false))
                            .labelsHidden()
                            .disabled(true)
                        Text(translate("Unavailable on macOS")).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if draft.killSwitch {
                    warning("This profile requires Kill Switch. This build cannot start it.").gridCellColumns(2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AppPalette.surface(colorScheme))
        .sheet(isPresented: Self.dnsPresentationBinding($dnsDraft, isCurrent: isCurrent)) {
            if let openingDraft = dnsDraft {
                let editing = Self.dnsEditingBinding($dnsDraft, fallback: openingDraft,
                                                     isCurrent: isCurrent)
                NetworkDNSForm(draft: editing, translate: translate) { accepted in
                    guard isCurrent() else { return }
                    Self.closeDNS(accept: accepted, editing: $dnsDraft, into: $draft)
                }
            }
        }
    }

    private var mtuField: some View {
        networkRow(translate("MTU")) {
            TextField(translate("MTU"), text: $draft.mtu, prompt: Text(translate("Automatic")))
                .networkTextField()
        }
    }

    private var dnsField: some View {
        networkRow(translate(draft.wireGuardFields == nil ? "DNS" : "WireGuard DNS")) {
            Button {
                presentDNS()
            } label: {
                HStack(spacing: 8) {
                    Text(draft.encrypted ? translate("DNS over HTTPS") :
                            draft.addresses.isEmpty ? translate("Default DNS") : draft.addresses.joined(separator: ", "))
                    Text(translate("Configure…"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .networkOutline()
            }
            .buttonStyle(.borderless)
        }
    }

    static func systemInterfaceValue(_ actualInterface: String?, translate: (String) -> String) -> String {
        if let name = actualInterface?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return translate("Assigned automatically by macOS")
    }

    private func presentDNS() {
        dnsPresentationID = UUID()
        Self.openDNS(from: draft, into: $dnsDraft)
    }

    static func openDNS(from draft: NetworkDraft, into editing: Binding<NetworkDraft?>) {
        editing.wrappedValue = draft
    }

    static func dnsPresentationBinding(_ editing: Binding<NetworkDraft?>,
                                       isCurrent: @escaping () -> Bool) -> Binding<Bool> {
        Binding(get: { isCurrent() && editing.wrappedValue != nil }, set: { presented in
            if !presented, isCurrent() { editing.wrappedValue = nil }
        })
    }

    static func dnsEditingBinding(_ editing: Binding<NetworkDraft?>, fallback: NetworkDraft,
                                  isCurrent: @escaping () -> Bool) -> Binding<NetworkDraft> {
        Binding(get: { isCurrent() ? editing.wrappedValue ?? fallback : fallback }, set: { updated in
            guard isCurrent(), editing.wrappedValue != nil else { return }
            editing.wrappedValue = updated
        })
    }

    static func closeDNS(accept: Bool, editing: Binding<NetworkDraft?>, into destination: Binding<NetworkDraft>) {
        if accept, let edited = editing.wrappedValue, edited.dnsError == nil {
            var draft = destination.wrappedValue
            draft.addresses = edited.addresses
            draft.encrypted = edited.encrypted
            draft.servers = edited.servers
            destination.wrappedValue = draft
        }
        editing.wrappedValue = nil
    }

    private func warning(_ text: String) -> some View {
        Text(translate(text)).foregroundStyle(.red)
    }
}

struct NetworkDNSForm: View {
    @Environment(\.colorScheme) private var colorScheme
    enum Field: Hashable { case dns(Int), url(Int), bootstrap(Int) }
    @FocusState private var focused: Field?
    @State private var expandedServers: [Int: Bool] = [:]
    @Binding var draft: NetworkDraft
    let translate: (String) -> String
    let dismiss: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(translate("DNS settings"))
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(AppPalette.canvas(colorScheme))
                .accessibilityAddTraits(.isHeader)
            Divider()
            ViewThatFits(in: .vertical) {
                dnsContent.fixedSize(horizontal: false, vertical: true)
                ScrollView { dnsContent }
            }
            .frame(maxHeight: 420)
            Divider()
            HStack(spacing: 8) {
                Spacer()
                Button { dismiss(false) } label: {
                    Text(translate("Cancel")).networkOutline()
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                Button { dismiss(true) } label: {
                    Text(translate("OK")).networkOutline()
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.dnsError != nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(AppPalette.surface(colorScheme))
        .frame(width: 460)
        .task {
            focused = Self.initialFocus(for: draft)
        }
    }

    private var dnsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                networkRow(translate("DNS mode")) {
                    Picker(translate("DNS mode"), selection: $draft.encrypted) {
                        Text(translate("Ordinary DNS")).tag(false)
                        Text(translate("DNS over HTTPS")).tag(true)
                    }
                    .networkPicker()
                }
                if draft.wireGuardFields != nil {
                    Text(translate("WireGuard DNS")).networkSectionHeading().gridCellColumns(2)
                }
                ForEach(draft.addresses.indices, id: \.self) { i in
                    let label = String(format: translate("DNS %lld"), Int64(i + 1))
                    networkRow(label) {
                        HStack(spacing: 6) {
                            TextField(label, text: $draft.addresses[i], prompt: Text("1.1.1.1"))
                                .networkTextField()
                                .focused($focused, equals: .dns(i))
                            controls($draft.addresses, i)
                        }
                    }
                    if draft.dnsError == .dns(i) {
                        warning(i >= 4 ? "Enter at most four IP addresses." : "Use up to four distinct unicast IPv4 addresses.")
                            .gridCellColumns(2)
                    }
                }
                networkRow(draft.addresses.isEmpty ? translate("Default DNS") : "") {
                    Button {
                        if let index = Self.appendRow("", to: $draft.addresses) {
                            focused = .dns(index)
                        }
                    } label: {
                        Label(translate("Add DNS address"), systemImage: "plus").networkOutline()
                    }
                    .buttonStyle(.borderless)
                    .disabled(draft.addresses.count >= 4)
                }
            }
            if draft.encrypted { servers }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    static func initialFocus(for draft: NetworkDraft) -> Field? {
        switch draft.dnsError {
        case .dns(let index): return .dns(index)
        case .server(let index) where draft.servers.indices.contains(index): return .url(index)
        case .bootstrap(let index): return .bootstrap(index)
        default: return nil
        }
    }

    private var servers: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(translate("DoH servers")).networkSectionHeading()
            Menu {
                ForEach(Self.serverMenuChoices(translate: translate), id: \.title) { choice in
                    Button(choice.title) {
                        if let index = choice.append(to: $draft.servers), choice.preset == nil {
                            focused = .url(index)
                        }
                    }
                }
            } label: {
                Label(translate("Add server"), systemImage: "plus").networkOutline()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(draft.servers.count >= 4)
            ForEach(draft.servers.indices, id: \.self) { i in
                HStack(alignment: .top) {
                    DisclosureGroup(isExpanded: serverExpansion(at: i)) {
                        TextField(translate("HTTPS URL"), text: $draft.servers[i].url,
                                  prompt: Text("https://dns.example/dns-query"))
                            .networkTextField()
                            .focused($focused, equals: .url(i))
                        if draft.dnsError == .server(i) { warning("Use a distinct HTTPS hostname and path without credentials, query or fragment.") }
                        TextField(translate("Bootstrap IPs"), text: $draft.servers[i].bootstrap,
                                  prompt: Text("1.1.1.1, 1.0.0.1"))
                            .networkTextField()
                            .focused($focused, equals: .bootstrap(i))
                        if draft.dnsError == .bootstrap(i) { warning("Enter one to four distinct, usable IPs separated by commas.") }
                    } label: {
                        Text(Self.presetName(for: draft.servers[i]) ?? translate("Custom server"))
                    }
                    controls($draft.servers, i, onChange: { expandedServers.removeAll() })
                }
            }
            if draft.servers.isEmpty {
                Text(translate("Add a DoH server.")).foregroundStyle(.secondary)
            }
        }
    }

    private func serverExpansion(at index: Int) -> Binding<Bool> {
        Binding {
            guard draft.servers.indices.contains(index) else { return false }
            if focused == .url(index) || focused == .bootstrap(index) ||
                draft.dnsError == .server(index) || draft.dnsError == .bootstrap(index) {
                return true
            }
            return expandedServers[index] ?? (Self.presetName(for: draft.servers[index]) == nil)
        } set: { expanded in
            if !expanded, focused == .url(index) || focused == .bootstrap(index) {
                focused = nil
            }
            expandedServers[index] = expanded
        }
    }

    struct ServerMenuChoice {
        let title: String
        let preset: NetworkDraft.Server?

        func append(to servers: Binding<[NetworkDraft.Server]>) -> Int? {
            NetworkDNSForm.appendRow(preset ?? .init(), to: servers)
        }
    }

    static func serverMenuChoices(translate: (String) -> String) -> [ServerMenuChoice] {
        NetworkDraft.Server.presets.map { ServerMenuChoice(title: $0.0, preset: $0.1) } +
            [ServerMenuChoice(title: translate("Custom server…"), preset: nil)]
    }

    static func presetName(for server: NetworkDraft.Server) -> String? {
        NetworkDraft.Server.presets.first(where: { $0.1 == server })?.0
    }

    static func appendRow<T>(_ value: T, to items: Binding<[T]>) -> Int? {
        var rows = items.wrappedValue
        guard rows.count < 4 else { return nil }
        rows.append(value)
        items.wrappedValue = rows
        return rows.count - 1
    }

    static func moveRow<T>(in items: Binding<[T]>, from source: Int, to destination: Int) {
        var rows = items.wrappedValue
        guard rows.indices.contains(source), rows.indices.contains(destination) else { return }
        rows.swapAt(source, destination)
        items.wrappedValue = rows
    }

    private func controls<T>(_ items: Binding<[T]>, _ i: Int, onChange: @escaping () -> Void = {}) -> some View {
        HStack {
            Button(translate("Move up"), systemImage: "arrow.up") {
                focused = nil
                Self.moveRow(in: items, from: i, to: i - 1)
                onChange()
            }.disabled(i == 0)
            Button(translate("Move down"), systemImage: "arrow.down") {
                focused = nil
                Self.moveRow(in: items, from: i, to: i + 1)
                onChange()
            }
                .disabled(i + 1 >= items.wrappedValue.count)
            Button(translate("Delete"), systemImage: "trash") {
                focused = nil
                items.wrappedValue.remove(at: i)
                onChange()
            }
        }.labelStyle(.iconOnly).buttonStyle(.borderless)
    }

    private func warning(_ text: String) -> some View {
        Text(translate(text)).foregroundStyle(.red)
    }
}

private func networkRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    GridRow {
        Text(title)
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension TextField {
    @MainActor
    func networkTextField() -> some View {
        self.textFieldStyle(.plain)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .networkOutline()
    }
}

private extension View {
    @MainActor
    func networkPicker() -> some View {
        self.labelsHidden()
            .pickerStyle(.menu)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .networkOutline()
    }
}

private extension View {
    func networkOutline() -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return self
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(Color.secondary.opacity(0.35)).allowsHitTesting(false) }
            .contentShape(shape)
    }

    func networkSectionHeading() -> some View {
        self.font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }
}
