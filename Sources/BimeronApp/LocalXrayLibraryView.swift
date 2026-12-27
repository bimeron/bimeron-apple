import BimeronModel
import SwiftUI

struct LocalXrayLibraryView: View {
    let model: AppModel
    let revision: UUID
    let open: (UUID) -> Void
    @State private var rows: [LocalXrayStore.Row] = []
    @State private var unavailable = false
    @FocusState private var focused: UUID?

    var body: some View {
        if unavailable || !rows.isEmpty {
            VStack(alignment: .leading) {
                Text(model.t("Xray sources")).font(.headline)
                if unavailable { Text(model.t("Could not read Xray sources.")).foregroundStyle(.secondary) }
                ScrollView {
                    ForEach(rows) { row in
                        Button(LocalXrayView.displayName(row.name)) { open(row.id) }
                            .buttonStyle(LocalXrayOutlineButtonStyle())
                            .focused($focused, equals: row.id)
                            .onKeyPress(.rightArrow) { open(row.id); return .handled }
                    }
                }
                .frame(maxHeight: 125)
            }
            .task(id: revision, load)
        } else {
            Color.clear.frame(height: 0).task(id: revision, load)
        }
    }

    @MainActor private func load() async {
        do {
            rows = try await model.xrayStore().rows().filter { !$0.isSubscription }
            unavailable = false
        } catch { unavailable = true }
    }
}
