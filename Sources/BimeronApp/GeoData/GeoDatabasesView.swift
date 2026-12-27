import BimeronGeoData
import SwiftUI

struct GeoDatabasesView: View {
    @Environment(\.colorScheme) private var colorScheme
    enum Action { case download, chooseFile, verify, disable, cancel }
    let manifest: GeoManifest?
    let downloading: GeoDataKind?
    let perform: (GeoDataKind, Action) -> Void
    @Binding var offerRestart: Bool
    let apply: (GeoApplyChoice) -> Void
    var canUpdate = true
    var fixtureMode = false
    var translate: (String) -> String = { $0 }
    var showsTitle = true
    @Environment(\.locale) private var locale
    var initiallyExpanded: Set<GeoDataKind> = []
    @State private var expansion: [GeoDataKind: Bool] = [:]
    var initiallyOpenActions: GeoDataKind? = nil
    @State private var changedActions = false
    @State private var openActions: GeoDataKind?
    @State private var now = Date()

    private var activeActions: GeoDataKind? { changedActions ? openActions : initiallyOpenActions }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsTitle { Text(translate("Installed databases")).font(.headline) }
            VStack(alignment: .leading, spacing: 8) {
                Text(translate("Country and site rules use these databases across all profiles."))
                Text(fixtureMode ? translate("Synthetic GeoData") : "Loyalsoldier · GitHub · GPL-3.0").foregroundStyle(.secondary)
                ForEach(GeoDataKind.allCases, id: \.self) { kind in
                    Divider()
                    VStack(alignment: .leading) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(translate(kind == .geoip ? "Countries" : "Sites"))
                                .frame(width: 62, alignment: .leading)
                            if downloading == kind {
                                ProgressView(translate("Downloading…"))
                                Spacer()
                                Button(translate("Cancel")) { perform(kind, .cancel) }
                            } else {
                                if let entry = manifest?[kind] {
                                    DisclosureGroup(entry.release.version, isExpanded: Binding(
                                        get: { expansion[kind] ?? initiallyExpanded.contains(kind) },
                                        set: { expansion[kind] = $0 }
                                    )) {
                                        Text(entry.release.source.provenance)
                                        Text(entry.release.license)
                                        Text(translate("Manifest verification date") + ": " + entry.verifiedAt.formatted(.dateTime.locale(locale)))
                                        Text(entry.release.source.sha256).textSelection(.enabled)
                                    }
                                    if manifest?.due(at: now).contains(kind) == true {
                                        Text(translate("Update check due"))
                                    }
                                } else {
                                    Text(translate("Not used")).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(translate("Actions")) {
                                    let wasOpen = activeActions == kind
                                    changedActions = true
                                    openActions = wasOpen ? nil : kind
                                }
                                .disabled(!canUpdate || downloading != nil)
                            }
                        }
                        if activeActions == kind && downloading == nil && canUpdate {
                            VStack(alignment: .leading, spacing: 8) {
                                Button(translate(fixtureMode ? "Simulate download" : "Download from Loyalsoldier")) {
                                    perform(kind, .download)
                                }
                                Button(translate(fixtureMode ? "Import sample file" : "Choose own file…")) {
                                    perform(kind, .chooseFile)
                                }
                                if manifest?[kind] != nil {
                                    Button(translate("Check again")) { perform(kind, .verify) }
                                    Button(translate("Disable database")) { perform(kind, .disable) }
                                }
                            }
                            .padding(.leading)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(AppPalette.border(colorScheme))
                    .allowsHitTesting(false)
            }
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                do { try await Task.sleep(for: .seconds(GeoManifest.checkInterval)) }
                catch { break }
            }
        }
        .alert(translate("Restart the tunnel to apply updated databases?"), isPresented: $offerRestart) {
            Button(translate("Later"), role: .cancel) { apply(.later) }.keyboardShortcut(.defaultAction)
            Button(translate("Now")) { apply(.now) }
        }
    }
}
