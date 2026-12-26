import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test func localXrayReviewReadsChangedFileBeforeExplicitSave() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let file = directory.appending(path: "source.jsonc")
    let entry = #"{"dns":{"servers":["https://example.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let originalBytes = Data("[\(entry)]".utf8)
    try originalBytes.write(to: file)
    var source = try LocalXrayView.inspectDraft(file: file, text: "", previous: nil)
    try source.select(0) { _ in }
    let saved = try await store.save(name: "Fixture", source: source, file: file)

    let editedBytes = Data("[\r\n// Retain the source comment\r\nnull, /* moved */ \(entry)\r\n]".utf8)
    try editedBytes.write(to: file)
    let inspected = try LocalXrayView.inspectDraft(file: file, text: "", previous: saved.source)
    #expect(inspected.entries[0].rejectionCode == "entry_invalid")
    let candidate = try inspected.choosing(1, savedSource: saved.source)
    #expect(!candidate.saveImmediately)
    let beforeSave = try await store.load(saved.id, inspect: LocalXrayCatalog.inspect)
    #expect(beforeSave.source.bytes == originalBytes)
    #expect(beforeSave.source.selection?.index == 0)

    try Data("[]".utf8).write(to: file)
    await #expect(throws: LocalXraySource.Failure.stale) {
        try await store.save(name: saved.name, source: candidate.preview, replacing: saved)
    }
    try editedBytes.write(to: file)
    _ = try await store.save(name: saved.name, source: candidate.preview, replacing: saved)
    let afterSave = try await LocalXrayStore(directory: directory).load(saved.id, inspect: LocalXrayCatalog.inspect)
    #expect(afterSave.source.bytes == editedBytes)
    #expect(afterSave.source.selection?.index == 1)
}

@Test func localXrayReviewDistinguishesSyntaxFromEmptyGroup() {
    #expect(throws: LocalXraySource.Failure.emptyGroup) {
        try LocalXrayView.inspectDraft(file: nil, text: "[]", previous: nil)
    }
    #expect(throws: LocalXraySource.Failure.syntax(line: 2, column: 1)) {
        try LocalXrayView.inspectDraft(file: nil, text: "[\n/*", previous: nil)
    }
    #expect(LocalXrayView.inspectionMessage(.emptyGroup) == "The Xray array must contain at least one entry.")
    #expect(LocalXrayView.inspectionMessage(.syntax(line: 2, column: 1)) == "Invalid JSON at line 2, column 1.")
}

@Test func localXrayReloadReadsConcurrentRevisionWithoutWritingDraft() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let entry = #"{"dns":{"servers":["https://example.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let original = try LocalXrayView.inspectDraft(file: nil, text: entry, previous: nil)
    let editing = try await store.save(name: "Original", source: original)
    let draft = try LocalXrayView.inspectDraft(file: nil, text: "// my draft\n" + entry, previous: original)
    let concurrent = try await store.save(name: "Other edit", source: original, replacing: editing)

    await #expect(throws: LocalXraySource.Failure.stale) {
        try await store.save(name: "My draft", source: draft, replacing: editing)
    }
    let editingIsCurrent = try await store.isCurrent(editing)
    #expect(!editingIsCurrent)
    let reloaded = try await LocalXrayView.readSavedVersion(editing.id, from: store)
    #expect(reloaded.name == concurrent.name)
    #expect(reloaded.source.bytes == original.bytes)
    #expect(draft.bytes == Data(("// my draft\n" + entry).utf8))
    #expect(try await store.isCurrent(reloaded))

    let newDraft = try LocalXrayView.inspectDraft(file: nil, text: "// new edit\n" + entry, previous: reloaded.source)
    let saved = try await store.save(name: reloaded.name, source: newDraft, replacing: reloaded)
    #expect(saved.source.bytes == newDraft.bytes)
}

@Test @MainActor func localXrayCloneOpensWithoutSavingOrKeepingSourceIdentity() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let text = #"{"dns":{"servers":["https://example.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let source = try LocalXrayView.inspectDraft(file: nil, text: text, previous: nil)
    let saved = try await store.save(name: "Original", source: source)
    let editor = LocalXrayView(store: store, cloning: saved) { _ in Issue.record("Unexpected save") }
    #expect(editor.existing == nil)
    #expect(editor.initialFile == nil)
    #expect(editor.title == LocalizedStringKey("Clone Xray JSON"))
    #expect(!editor.allowsNewSourceControls)
    let rows = try await store.rows()
    #expect(rows.map(\.id) == [saved.id])
}

@Test @MainActor func localXrayCloneUsesReviewedEditsWithoutChangingOriginal() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let original = #"{"remarks":"Original","dns":{"servers":["https://example.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let source = try LocalXrayView.inspectDraft(file: nil, text: original, previous: nil)
    let saved = try await store.save(name: "Original", source: source)
    let edited = original.replacingOccurrences(of: "Original", with: "Edited")
    let preview = try LocalXrayView.inspectDraft(file: nil, text: edited, previous: saved.source)
    let clone = LocalXrayView(store: store, cloning: preview, name: saved.name) { _ in
        Issue.record("Opening the editor must not save")
    }
    #expect(clone.draftText == edited)
    #expect(clone.existing == nil)
    let unchanged = try await store.load(saved.id, inspect: LocalXrayCatalog.inspect)
    #expect(unchanged.source.bytes == Data(original.utf8))
    #expect(try await store.rows().count == 1)
}

@Test @MainActor func localXrayColorsPreserveUnicodeAndCommentBoundaries() {
    let source = #"""
    {"🧪": "https://example.invalid", /* 📝 */ "next": "a\"b"}
    """#
    let rendered = LocalXrayEditor.colors(source).map { (source as NSString).substring(with: $0.0) }
    #expect(rendered == [#""🧪""#, #""https://example.invalid""#, "/* 📝 */", #""next""#, #""a\"b""#])
    #expect(LocalXrayEditor.colors(String(repeating: " ", count: LocalXraySource.byteLimit + 1)).isEmpty)
}

@Test func localXrayCaretUsesUTF8ColumnsAndUTF16Selection() {
    let source = "head\r\n🧪é?"
    #expect(LocalXrayEditor.caret(in: source, line: 2, column: 7) == 9)
    #expect(LocalXrayEditor.caret(in: source, line: 2, column: 2) == 6)
    #expect(LocalXrayEditor.caret(in: source, line: 3, column: 1) == nil)
}

@Test @MainActor func localXrayHighlightingStopsAtByteAndTokenBoundaries() {
    let byteLimit = LocalXrayEditor.highlightByteLimit
    let atByteLimit = #""🧪""# + String(repeating: " ", count: byteLimit - 6)
    #expect(atByteLimit.utf8.count == byteLimit)
    #expect(LocalXrayEditor.colors(atByteLimit).count == 1)
    #expect(LocalXrayEditor.colors(atByteLimit + " ").isEmpty)

    let tokenLimit = LocalXrayEditor.highlightTokenLimit
    func array(_ count: Int) -> String {
        "[" + String(repeating: #""x","#, count: count - 1) + #""x"]"#
    }
    #expect(LocalXrayEditor.colors(array(tokenLimit)).count == tokenLimit)
    #expect(LocalXrayEditor.colors(array(tokenLimit + 1)).isEmpty)

    let dense = array(LocalXraySource.byteLimit / 4) + " "
    #expect(dense.utf8.count == LocalXraySource.byteLimit + 2)
    let exact = array(LocalXraySource.byteLimit / 4 - 1) + "   "
    #expect(exact.utf8.count == LocalXraySource.byteLimit)
    #expect(LocalXrayEditor.colors(exact).isEmpty)
    #expect(LocalXrayEditor.caret(in: exact, line: 1, column: 2) == 1)
}

@Test func configEditorByteComparisonKeepsExternalUnicodeChanges() {
    let ownEdit = String(repeating: "a", count: LocalXraySource.byteLimit - 2) + "é"
    #expect(ConfigTextEditor.sameBytes(ownEdit, ownEdit))
    #expect(!ConfigTextEditor.sameBytes(ownEdit, ownEdit.dropLast() + "e\u{301}"))
    let external = "b" + ownEdit.dropFirst()
    #expect(!ConfigTextEditor.sameBytes(ownEdit, external))
}

@Test func localXrayCaretFindsErrorNearLargeDocumentEnd() async {
    let padding = String(repeating: "a", count: LocalXraySource.byteLimit - 7)
    let input = padding + "\n🧪é"
    #expect(input.utf8.count == LocalXraySource.byteLimit)
    let caret = await Task.detached {
        LocalXrayEditor.caret(in: input, line: 2, column: 7)
    }.value
    #expect(caret == padding.utf16.count + 4)
}

@Test @MainActor func localXrayDraftInputInvalidatesReviewOnlyOnEditorWrites() {
    let large = String(repeating: "x", count: 4 * 1024 * 1024)
    var draft = large
    var revision = 0
    let storage = Binding(get: { draft }, set: { draft = $0 })
    let input = LocalXrayView.draftInput(storage) { revision += 1 }

    input.wrappedValue = large + "é"
    #expect(revision == 1)
    #expect(draft.utf8.suffix(2).elementsEqual("é".utf8))
    storage.wrappedValue = "External e\u{301}"
    #expect(input.wrappedValue.utf8.elementsEqual("External e\u{301}".utf8))
    #expect(revision == 1)
    input.wrappedValue = "Edited after Review"
    #expect(draft == "Edited after Review")
    #expect(revision == 2)
}

@Test @MainActor func localXrayCloneHidesEmbeddedURLInGroupTitleWithoutChangingRaw() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let remarks = "Cedar hTtPs://fixture.invalid/private?value=synthetic West"
    let text = """
    [{"remarks":"\(remarks)","dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}]
    """
    let original = try LocalXrayView.inspectDraft(file: nil, text: text, previous: nil)
    let clone = LocalXrayView(store: store, cloning: original, name: "Original") { _ in
        Issue.record("Opening a clone must not save")
    }
    let preview = try LocalXrayView.inspectDraft(file: nil, text: clone.draftText, previous: nil)
    let row = try #require(preview.entries.first)
    #expect(row.suggestedName == remarks)
    #expect(LocalXrayView.entryTitle(row, at: 0) == "1. Xray")
    #expect(preview.bytes == original.bytes)
    #expect(Data(clone.draftText.utf8) == Data(text.utf8))
}
