import BimeronGeoData
import BimeronModel
import SwiftUI

struct RoutingRowEditor: View {
    @State var draft: RoutingRowDraft
    let wireGuard: Bool
    let catalog: (GeoDataKind) -> [GeoGroup]
    let installed: (GeoDataKind) -> Set<String>?
    let t: (String) -> String
    let save: (RoutingRule) -> Void
    @Environment(\.dismiss) private var dismiss

    private var geoKind: GeoDataKind? {
        switch draft.rule.type {
        case "GeoIP": .geoip
        case "GeoSite": .geosite
        default: nil
        }
    }

    var body: some View {
        let candidate = draft.validatedRule(wireGuard: wireGuard)
        VStack(alignment: .leading, spacing: 9) {
            Text(t(draft.isNew ? "Add routing rule" : "Edit routing rule"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
            Divider()
            Toggle(t("On"), isOn: $draft.rule.enabled)
            Picker(t("Type"), selection: Binding(get: { draft.rule.type }, set: { type in
                draft.selectType(type, wireGuard: wireGuard)
            })) {
                ForEach(RoutingMatcherChoice.allCases, id: \.rawValue) { choice in
                    Text(t(choice.title))
                        .tag(choice.rawValue)
                        .disabled(!choice.isAvailable(wireGuard: wireGuard))
                }
            }
            if let geoKind, !wireGuard {
                GeoGroupPicker(selection: groups(geoKind), catalog: catalog(geoKind), installed: installed(geoKind), t: t)
                    .frame(minHeight: 240)
            } else {
                TextField(t("Destination"), text: $draft.rule.destination,
                          prompt: Text(draft.rule.type == "CIDR" ? "192.0.2.1, 2001:db8::/32" : "example.com"))
            }
            if !draft.rule.isSupported(wireGuard: wireGuard) {
                Text(t("WireGuard and AmneziaWG support only IP / CIDR and Domain rules. Disable this rule or change its type."))
                    .foregroundStyle(.secondary)
            }
            if candidate == nil && draft.rule.isSupported(wireGuard: wireGuard) { Text(t("Invalid routing destination")).foregroundStyle(.red) }
            Picker(t("Action"), selection: Binding(
                get: { draft.rule.action },
                set: { draft.selectAction($0) }
            )) {
                ForEach(RouteAction.allCases, id: \.rawValue) { action in
                    Text(t(action.routingTitle)).tag(action.rawValue)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Spacer()
                Button(t("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("Save")) {
                    guard let candidate else { return }
                    save(candidate)
                    dismiss()
                }
                .disabled(candidate == nil)
                .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(RoutingOutlineButtonStyle())
        }.padding(14).frame(minWidth: 420)
    }

    private func groups(_ kind: GeoDataKind) -> Binding<GeoSelection> {
        Binding {
            GeoSelection(kind: kind, selected: Set(draft.rule.destination.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }))
        } set: { value in
            draft.rule.destination = value.selected.sorted().joined(separator: ", ")
        }
    }
}
