import Foundation
import Testing
@testable import BimeronModel

private let first = #"{"remarks":"Neighbor","dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
private let chosen = #"{"remarks":"Selected","dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"blackhole"}]}"#
private let bytes = Data("[\(first),null,\(chosen)]".utf8)

@Test func localXrayHandoffUsesOnlySelectedOriginalIndex() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    var source = try LocalXraySource(origin: .text, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    try source.select(2) { _ in }
    let snapshot = try await store.save(name: "Private source name", source: source)
    let expected = try LocalXrayCatalog.selectedEnvelope(for: source, selection: #require(source.selection),
                                                         currentBytes: bytes)
    let delivered = try await store.handOffVerifiedSelection(in: snapshot, validate: { envelope in
        await Task.yield()
        #expect(envelope == expected)
    }, handOff: { envelope in
        #expect(envelope == expected)
        let record = try #require(JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        #expect(Set(record.keys) == ["version", "kind", "config"])
        let config = try #require(record["config"] as? [String: Any])
        #expect(config["remarks"] as? String == "Selected")
        #expect(!String(decoding: envelope, as: UTF8.self).contains("Neighbor"))
        #expect(!String(decoding: envelope, as: UTF8.self).contains("Private source name"))
        return envelope
    })
    #expect(delivered == expected)
}

@Test(arguments: [true, false])
func localXrayHandoffRejectsChangesDuringValidation(changeFile: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let file = directory.appending(path: "source.jsonc")
    try bytes.write(to: file)
    var source = try LocalXraySource(origin: .file, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    try source.select(2) { _ in }
    let snapshot = try await store.save(name: "Fixture", source: source, file: file)
    await #expect(throws: LocalXraySource.Failure.stale) {
        try await store.handOffVerifiedSelection(in: snapshot, validate: { _ in
            if changeFile {
                try Data("[\(chosen),null,\(first)]".utf8).write(to: file)
            } else {
                _ = try await store.select(0, in: snapshot)
            }
        }, handOff: { _ in
            Issue.record("A stale choice reached the handoff")
        })
    }
}

@Test func localXrayHandoffKeepsDuplicateKeysForCoreAdmission() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let duplicate = chosen.replacingOccurrences(of: #""protocol":"blackhole""#, with:
        #""protocol":"freedom", /* do not erase duplicate */ "protocol":"blackhole""#)
    let bytes = Data("[\(first), null, \(duplicate)]".utf8)
    var source = try LocalXraySource(origin: .text, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    try source.select(2) { _ in }
    let snapshot = try await store.save(name: "Fixture", source: source)
    await #expect(throws: LocalXraySource.Failure.unavailable) {
        try await store.handOffVerifiedSelection(in: snapshot, validate: { envelope in
            let raw = String(decoding: envelope, as: UTF8.self)
            #expect(raw.components(separatedBy: #""protocol""#).count == 3)
            #expect(!raw.contains("Neighbor"))
            #expect(!raw.contains("/*"))
            throw LocalXraySource.Failure.unavailable
        }, handOff: { _ in
            Issue.record("A rejected record reached the handoff")
        })
    }
}

@Test func localXrayCatalogueRejectsUnresolvedRoutingReferences() throws {
    let config = #"{"dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"freedom","tag":"direct"}],"routing":{"rules":[{"outboundTag":"missing"}]}}"#
    let valid = config.replacingOccurrences(of: "missing", with: "direct")
    let source = try LocalXraySource(origin: .text, bytes: Data("[\(config),\(valid)]".utf8),
                                     inspect: LocalXrayCatalog.inspect)
    #expect(source.entries.map(\.rejectionCode) == ["unresolved_outbound_tag", nil])
}

@Test func localXrayBOMGroupKeepsBothOriginalIndices() throws {
    let sourceBytes = Data([0xEF, 0xBB, 0xBF]) + Data("/* header */ [\(first),\(chosen)]".utf8)
    var source = try LocalXraySource(origin: .text, bytes: sourceBytes, inspect: LocalXrayCatalog.inspect)
    #expect(source.isGroup)
    #expect(source.entries.map(\.remarks) == ["Neighbor", "Selected"])
    for (index, expected) in ["Neighbor", "Selected"].enumerated() {
        try source.select(index) { _ in }
        let choice = try #require(source.selection)
        let envelope = try LocalXrayCatalog.selectedEnvelope(for: source, selection: choice, currentBytes: sourceBytes)
        let record = try #require(JSONSerialization.jsonObject(with: envelope) as? [String: Any])
        let config = try #require(record["config"] as? [String: Any])
        #expect(config["remarks"] as? String == expected)
    }
}

@Test func localXrayGroupOpensWhenSavedChoiceBecameUnavailable() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    var source = try LocalXraySource(origin: .text, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    try source.select(2) { _ in }
    let saved = try await store.save(name: "Fixture", source: source)
    let reopened = try await store.load(saved.id) { _ in
        .array([.init(remarks: "Neighbor"), .init(remarks: nil, rejectionCode: "entry_invalid"),
                .init(remarks: "Selected", rejectionCode: "unsupported_xray_feature")])
    }
    #expect(reopened.source.isGroup)
    #expect(reopened.source.entries.count == 3)
    #expect(reopened.source.selection == nil)
    #expect(try await store.isCurrent(reopened))
    await #expect(throws: LocalXraySource.Failure.unavailable) {
        try await store.handOffVerifiedSelection(in: reopened, validate: { _ in
            Issue.record("An unavailable selection reached validation")
        }, handOff: { _ in Issue.record("An unavailable selection reached the handoff") })
    }
}
