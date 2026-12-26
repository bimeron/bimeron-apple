import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@Test func localXrayInlineGroupShowsPersistedChoiceAtOriginalIndex() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let cedar = #"{"remarks":"Cedar","dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let delta = cedar.replacingOccurrences(of: "Cedar", with: "Delta")
    let single = try LocalXraySource(origin: .text, bytes: Data(cedar.utf8), inspect: LocalXrayCatalog.inspect)
    let object = try await store.save(name: "Object", source: single)
    let group = try LocalXraySource(origin: .text, bytes: Data("[\(cedar),null,\(delta)]".utf8),
                                    inspect: LocalXrayCatalog.inspect)
    let saved = try await store.save(name: "Group", source: group)

    let initial = try await LocalXrayLibraryRow.load(from: store)
    #expect(initial.map(\.id) == [saved.id, object.id])
    #expect(initial.first?.selectedName == nil)
    #expect(initial.last?.isGroup == false)
    let opened = try await LocalXrayGroupContents.load(saved.id, from: store)
    #expect(opened.source.entries[1].rejectionCode == "entry_invalid")
    #expect(LocalXrayGroupContents.nextUsableIndex(in: opened.source, from: 0, forward: true) == 2)
    #expect(LocalXrayGroupContents.nextUsableIndex(in: opened.source, from: 2, forward: false) == 0)
    #expect(LocalXrayGroupContents.modeLabel(opened.source.entries[2], translate: { $0 }) == "Direct · Offline verification only")
    _ = try await LocalXrayGroupContents.saveChoice(2, in: opened, store: store)
    let returned = try await LocalXrayLibraryRow.load(from: store)
    #expect(returned.first?.selectedName == "Delta")
    let reopened = try await LocalXrayGroupContents.load(saved.id, from: store)
    #expect(reopened.source.selection?.index == 2)
    await #expect(throws: LocalXraySource.Failure.wrongOrigin) {
        try await LocalXrayGroupContents.load(object.id, from: store)
    }
}
