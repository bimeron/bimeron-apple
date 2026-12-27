import Foundation
import Testing
import BimeronModel

private typealias Source = LocalXraySource
private let valid = Source.Entry(remarks: " Example\n")
private let rejected = Source.Entry(remarks: nil, rejectionCode: "unsupported_outbound")
private let mixed = Data("[{},null,{}]".utf8)

@Test func xraySelectionSurvivesOnlyTheInspectedVersion() throws {
    var source = try Source(origin: .file, bytes: mixed) { _ in .array([valid, rejected, valid]) }
    #expect(source.selection == nil)
    #expect(source.entries[2].suggestedName == "Example")
    for index in [-1, 1, 3] {
        #expect(throws: Source.Failure.unavailable) {
            try source.select(index) { _ in Issue.record("Unexpected write") }
        }
    }
    var stored = Data()
    try source.select(2) { stored = try JSONEncoder().encode($0) }
    let saved = try JSONDecoder().decode(Source.Selection.self, from: stored)
    let restored = try Source(origin: .file, bytes: mixed, restoring: saved) { _ in .array([valid, rejected, valid]) }
    #expect(try restored.checkedIndex(for: saved, currentBytes: mixed) == 2)
    #expect(throws: CocoaError.self) {
        try source.select(0) { _ in throw CocoaError(.fileWriteUnknown) }
    }
    #expect(source.selection == saved)
    let changed = Data("[{}, {},null]".utf8)
    #expect(throws: Source.Failure.stale) { try source.checkedIndex(for: saved, currentBytes: changed) }
    #expect(throws: Source.Failure.stale) {
        try Source(origin: .file, bytes: changed, restoring: saved) { _ in .array([valid, valid, rejected]) }
    }
    let refreshed = try source.replacing(with: changed, from: .file) { _ in .array([valid, valid, rejected]) }
    #expect(refreshed.selection == nil)
    try source.select(0) { _ in }
    #expect(throws: Source.Failure.stale) { try source.checkedIndex(for: saved, currentBytes: mixed) }
}

@Test func xrayShapeAndEditRules() throws {
    let object = try Source(origin: .file, bytes: Data("{}".utf8)) { _ in .object(valid) }
    #expect(object.selection?.index == 0)
    #expect(throws: Source.Failure.wrongOrigin) {
        try object.replacing(with: mixed, from: .file) { _ in .array([]) }
    }
    let text = try Source(origin: .text, bytes: Data("// note\n[{}]".utf8)) { bytes in
        #expect(bytes.starts(with: "// note".utf8))
        return .array([valid])
    }
    #expect(text.isGroup && text.selection == nil)
    let edited = try text.replacing(with: Data("{}".utf8), from: .text) { _ in .object(rejected) }
    #expect(edited.selection == nil)
    #expect(throws: Source.Failure.emptyGroup) {
        try text.replacing(with: Data("[]".utf8), from: .text) { _ in .array([]) }
    }
    #expect(throws: Source.Failure.syntax(line: 2, column: 1)) {
        try text.replacing(with: Data("[\n?".utf8), from: .text) { _ in
            throw Source.Failure.syntax(line: 2, column: 1)
        }
    }
}

@Test func xrayByteBoundary() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let object = Data(#"{"remarks":"é"}"#.utf8)
    var bytes = object + Data(repeating: 32, count: Source.byteLimit - object.count)
    #expect(bytes.count == Source.byteLimit)
    try bytes.write(to: url)
    let start = ContinuousClock.now
    let snapshot = try Source(origin: .file, bytes: Source.readFile(url)) { _ in .object(valid) }
    print("4 MiB read, UTF-8 validation and digest: \(start.duration(to: .now))")
    #expect(snapshot.bytes == bytes)
    bytes.append(32)
    #expect(bytes.count == Source.byteLimit + 1)
    try bytes.write(to: url)
    #expect(throws: Source.Failure.tooLarge) { try Source.readFile(url) }
    #expect(throws: Source.Failure.tooLarge) { try Source(origin: .text, bytes: bytes) { _ in .object(valid) } }
    #expect(throws: Source.Failure.invalidUTF8) {
        try Source(origin: .file, bytes: Data([255])) { _ in .object(valid) }
    }
}

@Test func xrayRejectsPipeAndDirectory() throws {
    let dir = FileManager.default.temporaryDirectory
    let pipe = dir.appending(path: UUID().uuidString)
    try #require(mkfifo(pipe.path, 0o600) == 0)
    defer { try? FileManager.default.removeItem(at: pipe) }
    for url in [pipe, dir] {
        #expect(throws: Source.Failure.invalidFile) { try Source.readFile(url) }
    }
}

@Test func xrayRefreshPreservesOnlyMatchingGroup() throws {
    let data = Data("// a\n[{}]".utf8)
    var source = try Source(origin: .file, bytes: data) { _ in .array([valid]) }
    try source.select(0) { _ in }
    let previous = try #require(source.selection)
    #expect(throws: Source.Failure.changedShape) {
        try source.replacing(with: Data("{}".utf8), from: .file) { _ in .object(valid) }
    }
    #expect(source.selection == previous && source.bytes == data)
    let same = try source.replacing(with: data, from: .file) { _ in .array([valid]) }
    #expect(same.selection == previous)
    let changed = try source.replacing(with: Data("// b\n[{}]".utf8), from: .file) { _ in .array([valid]) }
    #expect(changed.selection == nil)
    #expect(throws: Source.Failure.unavailable) {
        try Source(origin: .file, bytes: data, restoring: previous) { _ in .array([rejected]) }
    }
    var blocked = try Source(origin: .file, bytes: data) { _ in .array([rejected]) }
    #expect(blocked.selection == nil)
    #expect(throws: Source.Failure.unavailable) {
        try blocked.select(0) { _ in Issue.record("Unexpected write") }
    }
}

@Test func xrayStoreRestartAndConflicts() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try LocalXrayStore(directory: dir)
    let file = dir.appending(path: "fixture.jsonc")
    try mixed.write(to: file)
    let source = try Source(origin: .file, bytes: mixed) { _ in .array([valid, rejected, valid]) }
    let initial = try await store.save(name: "Fixture", source: source, file: file)
    let selected = try await store.select(2, in: initial)
    await #expect(throws: Source.Failure.stale) { try await store.select(0, in: initial) }
    try Data("[]".utf8).write(to: file)
    await #expect(throws: Source.Failure.stale) { try await store.select(0, in: selected) }
    let reopened = try LocalXrayStore(directory: dir)
    let rows = try await reopened.rows()
    #expect(rows.map(\.id) == [initial.id])
    #expect(rows.map(\.name) == ["Fixture"])
    let restored = try await reopened.load(initial.id) { _ in .array([valid, rejected, valid]) }
    #expect(restored.source.selection?.index == 2)
    #expect(restored.source.bytes == mixed)
    #expect(restored.file == file)
}

@Test func xrayOfflineCatalog() throws {
    let object = #"{"remarks":" A // B ","dns":{"servers":["https://example.test"]},"outbounds":[{"protocol":"freedom"}]}"#
    let unsupported = object.replacingOccurrences(of: "freedom", with: "unknown")
    let large = object.replacingOccurrences(of: " A // B ", with: String(repeating: "a", count: 65536))
    let bytes = Data("[/*first*/\(object), //comment\nnull,\(unsupported),\(large),\(object)]".utf8)
    let source = try Source(origin: .text, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    #expect(source.entries.map(\.rejectionCode) == [nil, "entry_invalid", "unsupported_xray_feature", "source_limit_exceeded", nil])
    #expect(source.entries[0].remarks == " A // B ")
    #expect(try LocalXrayCatalog.objects(bytes).count == 5)
    #expect(throws: Source.Failure.syntax(line: 2, column: 1)) {
        try LocalXrayCatalog.inspect(Data("[\n/*".utf8))
    }
}

@Test func xrayEnvelopeIncludesOnlySelectedObject() throws {
    let bytes = Data(#"[/*first*/{"remarks":"First"},{"remarks":"Second"}]"#.utf8)
    var source = try Source(origin: .text, bytes: bytes) { _ in .array([valid, valid]) }
    try source.select(1) { _ in }
    let choice = try #require(source.selection)
    let envelope = try LocalXrayCatalog.selectedEnvelope(for: source, selection: choice, currentBytes: bytes)
    let record = try #require(JSONSerialization.jsonObject(with: envelope) as? [String: Any])
    #expect(Set(record.keys) == ["version", "kind", "config"])
    #expect(record["version"] as? Int == 1)
    #expect(record["kind"] as? String == "XRAY_JSON")
    #expect(record["config"] as? [String: String] == ["remarks": "Second"])
    #expect(throws: Source.Failure.stale) {
        try LocalXrayCatalog.selectedEnvelope(for: source, selection: choice, currentBytes: bytes + Data([32]))
    }
}

@Test func xrayReplacementCanRetryAfterFileChangesBack() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try LocalXrayStore(directory: dir)
    let file = dir.appending(path: "fixture.jsonc")
    try mixed.write(to: file)
    var source = try Source(origin: .file, bytes: mixed) { _ in .array([valid, rejected, valid]) }
    try source.select(0) { _ in }
    let saved = try await store.save(name: "Fixture", source: source, file: file)
    let changed = Data("// edited\n[{},null,{}]".utf8)
    var candidate = try source.replacing(with: changed, from: .file) { _ in .array([valid, rejected, valid]) }
    try candidate.select(2) { _ in }
    await #expect(throws: Source.Failure.stale) {
        try await store.save(name: saved.name, source: candidate, replacing: saved)
    }
    let persisted = try await store.load(saved.id) { _ in .array([valid, rejected, valid]) }
    #expect(persisted.source.selection?.index == 0)
    #expect(candidate.selection?.index == 2)
    try changed.write(to: file)
    let retried = try await store.save(name: saved.name, source: candidate, replacing: saved)
    #expect(retried.source.selection == candidate.selection)
}


@Test func xrayNoUsableEntriesKeepsDiagnostics() throws {
    let bad = #"{"dns":{"servers":["https://example.test"]},"outbounds":[{"protocol":"unknown"}]}"#
    for input in [bad, "[null,\(bad)]"] {
        let source = try Source(origin: .text, bytes: Data(input.utf8), inspect: LocalXrayCatalog.inspect)
        #expect(!source.hasUsableEntries)
        #expect(source.selection == nil)
        #expect(source.entries.last?.rejectionCode == "unsupported_xray_feature")
    }
    let usable = bad.replacingOccurrences(of: "unknown", with: "freedom")
    let mixed = try Source(origin: .text, bytes: Data("[\(bad),\(usable)]".utf8), inspect: LocalXrayCatalog.inspect)
    #expect(mixed.hasUsableEntries)
}

@Test func xrayCancelDiscardsEditedSourceAndChoice() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try LocalXrayStore(directory: dir)
    let inspect: @Sendable (Data) throws -> Source.Inspection = { _ in .array([valid, valid]) }
    let original = try Source(origin: .text, bytes: Data("[{},{}]".utf8), inspect: inspect)
    let imported = try await store.save(name: "Fixture", source: original)
    let initialChoice = try original.choosing(0, savedSource: imported.source)
    #expect(initialChoice.saveImmediately)
    let saved = try await store.select(0, in: imported)

    let edited = try saved.source.replacing(with: Data("[/* draft */{},{}]".utf8), from: .text, inspect: inspect)
    let choice = try edited.choosing(1, savedSource: saved.source)
    #expect(choice.preview.selection?.index == 1)
    #expect(!choice.saveImmediately)
    // Cancel discards the preview. Only an immediate choice or explicit Save writes the store.
    let restored = try await store.load(saved.id, inspect: inspect)
    #expect(restored.source.bytes == original.bytes)
    #expect(restored.source.selection?.index == 0)
}

@Test func xrayLargeJSONCImportsReopensAndChecksEnvelopeLimits() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let file = directory.appending(path: "large.jsonc")

    let prefix = #"{"dns":{"servers":["https://dns.example.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}],"remarks":"Café"#
    let envelopeOverhead = #"{"version":1,"kind":"XRAY_JSON","config":"#.utf8.count + 1
    let padding = String(repeating: "a", count: 65_536 - envelopeOverhead - prefix.utf8.count - 2)
    let record = prefix + padding + "\"}"
    let oversizedRecord = prefix + padding + "a\"}"
    let entries = [oversizedRecord] + Array(repeating: record, count: 63)
    let body = Data(("[/* fixture */\n" + entries.joined(separator: ",\n") + "]").utf8)
    let bytes = body + Data(repeating: 32, count: Source.byteLimit - body.count)
    try bytes.write(to: file)

    let clock = ContinuousClock()
    let started = clock.now
    var source = try Source(origin: .file, bytes: Source.readFile(file), inspect: LocalXrayCatalog.inspect)
    let inspected = clock.now
    #expect(source.entries.count == 64)
    #expect(source.entries.first?.rejectionCode == "source_limit_exceeded")
    #expect(source.entries.dropFirst().allSatisfy { $0.rejectionCode == nil })
    try source.select(63) { _ in }
    let selection = try #require(source.selection)
    #expect(try LocalXrayCatalog.selectedEnvelope(for: source, selection: selection, currentBytes: bytes).count == 65_536)

    let saved = try await store.save(name: "Large fixture", source: source, file: file)
    let committed = clock.now
    try (bytes + Data([32])).write(to: file, options: .atomic)
    #expect(throws: Source.Failure.tooLarge) { try Source.readFile(file) }
    let reopened = try await LocalXrayStore(directory: directory).load(saved.id, inspect: LocalXrayCatalog.inspect)
    #expect(reopened.source.bytes == bytes)
    #expect(reopened.source.selection == selection)
    print("4 MiB JSONC: inspect \(started.duration(to: inspected)), select and save \(inspected.duration(to: committed)), reject oversize and reopen \(committed.duration(to: clock.now))")
}
