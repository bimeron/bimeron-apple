import BimeronModel
import Foundation

struct LocalXrayLibraryRow: Identifiable {
    let id: UUID
    let name: String
    let origin: LocalXraySource.Origin?
    let isGroup: Bool
    let selectedName: String?
    let hasUsableEntries: Bool

    static func load(from store: LocalXrayStore) async throws -> [Self] {
        let sources = try await store.rows().filter { !$0.isSubscription }
        var result: [Self] = []
        for source in sources {
            try Task.checkCancellation()
            let snapshot = try? await store.load(source.id, inspect: LocalXrayCatalog.inspect)
            let saved = snapshot?.source
            result.append(Self(id: source.id, name: LocalXrayView.displayName(source.name),
                               origin: saved?.origin, isGroup: saved?.isGroup == true,
                               selectedName: saved.flatMap { value in
                                   value.selection.map { LocalXrayView.displayName(value.entries[$0.index].suggestedName) }
                               }, hasUsableEntries: saved?.hasUsableEntries == true))
        }
        try Task.checkCancellation()
        return result
    }
}
