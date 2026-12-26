import Foundation
import Testing
@testable import BimeronGeoData

private let abcHash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private enum Failure: Error { case injected }

private actor Transport: GeoDataTransport {
    var chunks: [Data]
    let fail: Bool
    let cancel: Bool
    init(_ chunks: [Data], fail: Bool = false, cancel: Bool = false) {
        self.chunks = chunks; self.fail = fail; self.cancel = cancel
    }
    func nextChunk(maxBytes: Int) async throws -> Data? {
        if !chunks.isEmpty {
            let chunk = chunks.removeFirst()
            if cancel && chunks.isEmpty { withUnsafeCurrentTask { $0?.cancel() } }
            return chunk
        }
        if fail { throw Failure.injected }
        return nil
    }
}

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    func manager(validator: @escaping GeoDataManager.Validator = { _, _ in }) -> GeoDataManager {
        GeoDataManager(cacheDirectory: root, validator: validator)
    }
    var source: GeoDataSource { GeoDataSource(provenance: "synthetic test", checksumProvenance: "known test vector", sha256: abcHash) }
    func assertClean() throws {
        let files = FileManager.default.enumerator(atPath: root.path)!.allObjects as! [String]
        #expect(!files.contains { $0.contains(".staging-") })
    }
}

struct BimeronGeoDataTests {
    @Test func knownHashAndImmutableVersions() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let manual = f.root.appendingPathComponent("manual.dat")
        try Data("abc".utf8).write(to: manual)
        let manager = f.manager()
        #expect(try manager.inventory(file: manual, kind: .geoip).sha256 == abcHash)
        let first = try await manager.download(source: f.source, kind: .geoip, transport: Transport([Data("a".utf8), Data("bc".utf8)]))
        #expect(first.byteCount == 3)
        #expect(first.file.path.hasSuffix("\(abcHash)/geoip.dat"))
        let second = try await manager.download(source: f.source, kind: .geoip, transport: Transport([Data("abc".utf8)]))
        #expect(second == first)
        let newHash = "cb8379ac2098aa165029e3938a51da0bcecfc008fd6795f401178647f96c5b34"
        let source = GeoDataSource(provenance: "synthetic", checksumProvenance: "test", sha256: newHash)
        let next = try await manager.download(source: source, kind: .geoip, transport: Transport([Data("def".utf8)]))
        #expect(next.file != first.file)
        #expect(try Data(contentsOf: first.file) == Data("abc".utf8))
        #expect(try Data(contentsOf: manual) == Data("abc".utf8))
        try f.assertClean()
    }

    @Test func rejectsInvalidInputsAndFailures() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let cases: [Transport] = [Transport([]), Transport([Data()]),
            Transport([Data(repeating: 1, count: GeoDataManager.chunkBytes + 1)]),
            Transport([Data("corrupt".utf8)]), Transport([Data("a".utf8)], fail: true)]
        for transport in cases {
            await #expect(throws: (any Error).self) {
                try await f.manager().download(source: f.source, kind: .geosite, transport: transport)
            }
            try f.assertClean()
        }
        await #expect(throws: GeoDataError.invalidSource) {
            try await f.manager().download(source: GeoDataSource(provenance: "", checksumProvenance: "", sha256: "../bad"), kind: .geoip, transport: Transport([]))
        }
    }

    @Test func totalByteBound() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let chunk = Data(repeating: 0, count: GeoDataManager.chunkBytes)
        await #expect(throws: GeoDataError.invalidSize) {
            try await f.manager().download(source: f.source, kind: .geoip,
                transport: Transport(Array(repeating: chunk, count: 1025)))
        }
        try f.assertClean()
    }

    @Test func validatorAndAtomicFailurePreservePriorArtifact() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let first = try await f.manager().download(source: f.source, kind: .geoip, transport: Transport([Data("abc".utf8)]))
        let rejecting = f.manager { file, kind in
            #expect(kind == .geoip)
            #expect(try Data(contentsOf: file) == Data("abc".utf8))
            throw Failure.injected
        }
        var atomicFailure = f.manager()
        atomicFailure.beforePublication = { throw Failure.injected }
        await #expect(throws: Failure.self) {
            try await atomicFailure.download(source: f.source, kind: .geosite, transport: Transport([Data("abc".utf8)]))
        }
        #expect(!FileManager.default.fileExists(atPath: first.file.deletingLastPathComponent().appendingPathComponent("geosite.dat").path))
        for manager in [rejecting, atomicFailure] {
            await #expect(throws: Failure.self) {
                try await manager.download(source: f.source, kind: .geoip, transport: Transport([Data("abc".utf8)]))
            }
            #expect(try Data(contentsOf: first.file) == Data("abc".utf8))
            try f.assertClean()
        }
    }

    @Test func cancellationAtStreamAndCommitBoundaries() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        for beforeCommit in [false, true] {
            let manager = f.manager { _, _ in
                if beforeCommit { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let task = Task {
                try await manager.download(source: f.source, kind: .geoip,
                    transport: Transport([Data("a".utf8), Data("bc".utf8)], cancel: !beforeCommit))
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(!FileManager.default.fileExists(atPath: f.root.appendingPathComponent(abcHash + "/geoip.dat").path))
            try f.assertClean()
        }
    }

    @Test func rejectsSymlinksAndCorruptExistingArtifact() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let external = f.root.appendingPathComponent("manual")
        try Data("external".utf8).write(to: external)
        let folder = f.root.appendingPathComponent(abcHash)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let final = folder.appendingPathComponent("geoip.dat")
        try FileManager.default.createSymbolicLink(at: final, withDestinationURL: external)
        await #expect(throws: (any Error).self) {
            try await f.manager().download(source: f.source, kind: .geoip, transport: Transport([Data("abc".utf8)]))
        }
        #expect(try Data(contentsOf: external) == Data("external".utf8))
        try FileManager.default.removeItem(at: final)
        try Data("corrupt".utf8).write(to: final)
        await #expect(throws: GeoDataError.checksumMismatch) {
            try await f.manager().download(source: f.source, kind: .geoip, transport: Transport([Data("abc".utf8)]))
        }
        #expect(try Data(contentsOf: final) == Data("corrupt".utf8))
        try f.assertClean()
    }
}

struct GeoPairTests {
    @Test func pinnedPairAndRollback() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        func download(_ bytes: String = "abc", fail: Bool = false) -> GeoChange {
            .download(release, Transport([Data(bytes.utf8)], fail: fail))
        }
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { pair in
            if pair.files.count == 1 { throw Failure.injected }
        }
        let first = try await store.update(geoip: download(), geosite: download())
        let pin = try #require(try await store.read())
        #expect(try await store.resolve(pin) == first)
        let verified = try #require(pin.geosite?.verifiedAt)
        #expect(pin.due(at: verified.addingTimeInterval(86399)).isEmpty)
        #expect(pin.due(at: verified.addingTimeInterval(86400)) == [.geoip, .geosite])
        await #expect(throws: Failure.self) {
            try await store.update(geoip: download(), geosite: download(fail: true))
        }
        await #expect(throws: GeoDataError.checksumMismatch) {
            try await store.update(geoip: .keep, geosite: download("bad"))
        }
        await #expect(throws: Failure.self) {
            try await store.update(geoip: .disable, geosite: .keep)
        }
        #expect(try await store.read() == pin)
        let off = try await store.update(geoip: .disable, geosite: .disable)
        await #expect(throws: GeoUpdateError.missingDatabase(.geoip)) {
            try await store.resolve(off.manifest, required: [.geoip])
        }
        #expect(try await store.resolve(pin) == first)
        try f.assertClean()
    }

    @Test func customIsNeverDue() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let local = f.root.appendingPathComponent("custom")
        try Data("abc".utf8).write(to: local)
        let release = GeoRelease(origin: .custom, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager()) { _ in }
        let result = try await store.update(geoip: .local(release, local), geosite: .disable)
        #expect(result.manifest.due(at: .distantFuture).isEmpty)
    }

    @Test func searchAndSession() {
        let groups = [GeoGroup(id: "abc", name: "Example", topic: "AI")]
        let selection = GeoSelection(kind: .geosite, selected: ["abc", "lost"])
        #expect(selection.rows(catalog: groups, installed: [], topic: "Other", search: "EXAM").first?.0.id == "abc")
        #expect(selection.rows(catalog: groups, installed: nil, search: "BC").first?.1 == .unknown)
        #expect(selection.rows(catalog: groups, installed: ["abc"], selectedOnly: true).last?.1 == .missing)
        #expect(selection.matches(["abc"]))
        #expect(!selection.matches(["other"]))
        #expect(!GeoApplyChoice.later.shouldRestart(expected: 1, current: 1))
        #expect(!GeoApplyChoice.now.shouldRestart(expected: 1, current: 2))
        #expect(GeoApplyChoice.now.shouldRestart(expected: 1, current: 1))
    }
}

extension GeoPairTests {
    @Test func manifestWriteFailurePreservesCurrent() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let store = GeoPairStore(manager: f.manager()) { _ in }
        let first = try await store.update(geoip: .disable, geosite: .disable)
        let current = f.root.appendingPathComponent("current.json")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: current.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: current.path) }
        await #expect(throws: (any Error).self) {
            try await store.update(geoip: .disable, geosite: .disable)
        }
        #expect(try await store.read() == first.manifest)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GEODATA_BENCHMARK"] == "1"))
    func maximumPair() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let file = f.root.appendingPathComponent("zeros")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(GeoDataManager.maximumBytes))
        try handle.close()
        let manager = f.manager()
        let hash = try manager.inventory(file: file, kind: .geoip).sha256
        let source = GeoDataSource(provenance: "zeros", checksumProvenance: "fixture", sha256: hash)
        let release = GeoRelease(origin: .custom, source: source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: manager) { _ in }
        let elapsed = try await ContinuousClock().measure {
            _ = try await store.update(geoip: .local(release, file), geosite: .local(release, file))
        }
        var usage = rusage()
        #expect(getrusage(RUSAGE_SELF, &usage) == 0)
        print("Pair update \(elapsed), process peak RSS \(usage.ru_maxrss) bytes")
    }
}

extension GeoPairTests {
    @Test func cancellationAndMissingPinnedFile() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { pair in
            if pair.files.isEmpty { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let first = try await store.update(geoip: .download(release, Transport([Data("abc".utf8)])),
                                           geosite: .disable)
        let task = Task { try await store.update(geoip: .disable, geosite: .disable) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await store.read() == first.manifest)
        let file = try #require(first.files[.geoip]?.file)
        try FileManager.default.removeItem(at: file)
        await #expect(throws: GeoUpdateError.missingDatabase(.geoip)) {
            try await store.resolve(first.manifest, required: [.geoip])
        }
    }
}

extension GeoPairTests {
    @Test func coreRequiresCompletePinAndRejectsLateCorruption() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { _ in }
        #expect(try await store.connectionSnapshot(hasActiveGeoRules: false) == nil)
        func download() -> GeoChange { .download(release, Transport([Data("abc".utf8)])) }
        _ = try await store.update(geoip: download(), geosite: .disable)
        await #expect(throws: GeoUpdateError.missingDatabase(.geosite)) {
            try await store.connectionSnapshot(hasActiveGeoRules: true)
        }
        let complete = try await store.update(geoip: .keep, geosite: download())
        let pin = try #require(try await store.connectionSnapshot(hasActiveGeoRules: true))
        #expect(try await store.verifyCurrent() == complete)
        try pin.withCorePair { version, ip, site in
            #expect(version == complete.manifest.id.uuidString)
            #expect(ip == Data("abc".utf8))
            #expect(site == Data("abc".utf8))
        }
        let file = try #require(pin.files[.geosite]?.file)
        try Data("bad".utf8).write(to: file)
        #expect(throws: GeoDataError.checksumMismatch) {
            try pin.withCorePair { _, _, _ in Issue.record("Corrupt pair reached Core") }
        }
    }
}

extension GeoPairTests {
    @Test func writerExclusionAndSessionPins() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let first = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let second = GeoRelease(origin: .loyalsoldier, source: .init(provenance: "fixture", checksumProvenance: "vector",
            sha256: "cb8379ac2098aa165029e3938a51da0bcecfc008fd6795f401178647f96c5b34"), license: "fixture", version: "2")
        let other = GeoPairStore(manager: f.manager()) { _ in }
        let writer = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [first, second], .geosite: [first]]) { _ in
            await #expect(throws: GeoUpdateError.busy) {
                try await other.update(geoip: .disable, geosite: .disable)
            }
        }
        func download(_ release: GeoRelease, _ bytes: String) -> GeoChange {
            .download(release, Transport([Data(bytes.utf8)]))
        }
        await #expect(throws: GeoDataError.invalidSource) {
            try await other.update(geoip: download(first, "abc"), geosite: .disable)
        }
        let original = try await writer.update(geoip: download(first, "abc"), geosite: download(first, "abc"))
        let session = UUID()
        await #expect(throws: Failure.self) {
            try await writer.prepareConnection(session: session, hasActiveGeoRules: true) { _ in
                throw Failure.injected
            }
        }
        let receiver = GeoPairStore(manager: f.manager()) { _ in }
        let prepared = try await writer.prepareConnection(session: session, hasActiveGeoRules: true) { pin in
            let resolved = try await receiver.resolve(pin.manifest)
            #expect(resolved == original)
        }
        #expect(prepared == original)
        let updated = try await writer.update(geoip: download(second, "def"), geosite: .keep)
        #expect(updated.files[.geoip]?.sha256 != original.files[.geoip]?.sha256)
        #expect(try await writer.pinConnection(session: session, hasActiveGeoRules: true) == original)
        let next = UUID()
        #expect(try await writer.pinConnection(session: next, hasActiveGeoRules: true) == updated)
        #expect(!GeoApplyChoice.now.shouldRestart(expected: session, current: next))
        await writer.releaseConnection(session: session)
        #expect(try await writer.pinConnection(session: session, hasActiveGeoRules: true) == updated)
    }
}

extension GeoPairTests {
    @Test func verificationRejectsSupersededManifest() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let other = GeoPairStore(manager: f.manager()) { _ in }
        let first = try await other.update(geoip: .disable, geosite: .disable)
        let verifier = GeoPairStore(manager: f.manager()) { _ in
            _ = try await other.update(geoip: .disable, geosite: .disable)
        }
        await #expect(throws: GeoUpdateError.superseded) {
            try await verifier.verifyCurrent()
        }
        #expect(try await verifier.read()?.id != first.manifest.id)
    }
}

extension GeoPairTests {
    @Test func suggestedGroupsStayUnverifiedAndSelectionIgnoresTopic() {
        let catalog = GeoSuggestedCatalog.groups(for: .geosite)
        let selection = GeoSelection(kind: .geosite, selected: ["openai", "legacy"])
        let rows = selection.rows(catalog: catalog, installed: nil, topic: "Other", selectedOnly: true)
        #expect(Set(rows.map { $0.0.id }) == ["openai", "legacy"])
        #expect(rows.allSatisfy { $0.1 == .unknown })
        #expect(selection.rows(catalog: catalog, installed: nil, search: "zzzz").isEmpty)
        #expect(selection.selected == ["openai", "legacy"])
    }
}

extension GeoPairTests {
    @Test func whitespaceSearchKeepsTopicFilterAndSavedSelection() {
        let catalog = GeoSuggestedCatalog.groups(for: .geosite)
        let selection = GeoSelection(kind: .geosite, selected: ["openai"])
        let rows = selection.rows(catalog: catalog, installed: nil, topic: "Other", search: " \t\n ")
        #expect(rows.map { $0.0.id } == ["grafanalabs"])
        #expect(selection.selected == ["openai"])
        let matches = selection.rows(catalog: catalog, installed: nil, topic: "Other", search: "  openai  ")
        #expect(matches.map { $0.0.id } == ["openai"])
    }
}

extension GeoPairTests {
    @Test func groupDraftCancelConfirmAndReopen() throws {
        let original = GeoSelection(kind: .geosite, selected: ["openai"])
        let catalog = GeoSuggestedCatalog.groups(for: .geosite)
        var draft = GeoSelectionDraft(original)
        draft.selection.selected.insert("grafanalabs")
        let other = draft.selection.rows(catalog: catalog, installed: nil, topic: "Other")
        #expect(other.map { $0.0.id } == ["grafanalabs"])
        #expect(draft.selection.rows(catalog: catalog, installed: nil, search: "zzzz").isEmpty)
        #expect(GeoSelectionDraft(original).selection.selected == ["openai"])
        let accepted = try #require(draft.confirmed(against: original))
        #expect(GeoSelectionDraft(accepted).selection.selected == ["openai", "grafanalabs"])
        #expect(draft.confirmed(against: GeoSelection(kind: .geoip)) == nil)
        #expect(draft.confirmed(against: GeoSelection(kind: .geosite, selected: ["anthropic"])) == nil)
        let countries = GeoSuggestedCatalog.groups(for: .geoip)
        #expect(GeoSelection(kind: .geoip).rows(catalog: countries, installed: nil, topic: "Other").count
                == countries.count)
    }
}

extension GeoPairTests {
    @Test func discardedLongGroupDraftReopensWithCommittedGroups() {
        let ids = Set((1...30).map { "group-\($0)" })
        let committed = GeoSelection(kind: .geosite, selected: ids)
        do {
            var draft = GeoSelectionDraft(committed)
            draft.selection.selected.removeAll()
            draft.selection.selected.insert("replacement")
            #expect(draft.selection.selected == ["replacement"])
            // Cancel closes the editor without confirming its draft.
        }
        let reopened = GeoSelectionDraft(committed)
        #expect(reopened.selection.selected == ids)
        #expect(reopened.selection.rows(catalog: [], installed: nil, selectedOnly: true).count == 30)
    }
}

extension GeoPairTests {
    @Test func fullCatalogTopicsAndSearchIncludeGroupsBeyondSuggestions() {
        let extra = (1...120).map {
            GeoGroup(id: "fixture-\($0)", name: "Sample group \($0)", topic: $0.isMultiple(of: 2) ? "Other" : "Work")
        }
        let catalog = GeoSuggestedCatalog.groups(for: .geosite) + extra
        let selection = GeoSelection(kind: .geosite, selected: ["fixture-120", "openai"])
        #expect(GeoGroup.topics(in: catalog) == ["AI tools", "Other", "Technology and access", "Work"])
        let other = selection.rows(catalog: catalog, installed: nil, topic: "Other")
        #expect(other.count == 61)
        #expect(other.last?.0.id == "fixture-120")
        let searched = selection.rows(catalog: catalog, installed: nil, topic: "Work", search: "fixture-120")
        #expect(searched.map { $0.0.id } == ["fixture-120"])
        let chosen = selection.rows(catalog: catalog, installed: nil, topic: "Work", selectedOnly: true)
        #expect(Set(chosen.map { $0.0.id }) == ["fixture-120", "openai"])
        #expect(chosen.allSatisfy { $0.1 == .unknown })
    }
}

extension GeoPairTests {
    @Test func catalogSuggestionsDoNotEstablishAvailability() {
        let catalog = GeoSuggestedCatalog.groups(for: .geosite)
        let selection = GeoSelection(kind: .geosite)
        #expect(selection.rows(catalog: catalog, installed: nil).allSatisfy { $0.1 == .unknown })
        let verified = selection.rows(catalog: catalog, installed: ["openai"])
        #expect(verified.filter { $0.1 == .available }.map { $0.0.id } == ["openai"])
        #expect(verified.filter { $0.1 == .missing }.count == catalog.count - 1)
    }
}

extension GeoPairTests {
    @Test func installedGroupsRequireAnUnchangedVerifiedPair() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { _ in }
        let absent = try await store.installedGroups { _, _, _ in
            Issue.record("Incomplete pair reached the reader")
            return [:]
        }
        #expect(absent == nil)
        let pair = try await store.update(geoip: .download(release, Transport([Data("abc".utf8)])),
                                          geosite: .download(release, Transport([Data("abc".utf8)])))
        let groups = try await store.installedGroups { version, ip, site in
            #expect(version == pair.manifest.id.uuidString)
            #expect(ip == Data("abc".utf8) && site == ip)
            return [.geoip: ["ca"], .geosite: ["openai"]]
        }
        #expect(groups?[.geoip] == ["ca"])
        await #expect(throws: GeoUpdateError.superseded) {
            try await store.installedGroups { _, _, _ in
                _ = try await store.update(geoip: .keep, geosite: .keep)
                return [.geoip: ["ca"], .geosite: ["openai"]]
            }
        }
        let site = try #require(pair.files[.geosite]?.file)
        await #expect(throws: GeoDataError.checksumMismatch) {
            try await store.installedGroups { _, _, _ in
                try Data("bad".utf8).write(to: site)
                return [.geoip: ["ca"], .geosite: ["openai"]]
            }
        }
    }
}

extension GeoPairTests {
    @Test func groupAvailabilityIgnoresCaseAndPreservesSavedID() {
        var selection = GeoSelection(kind: .geosite, selected: ["OpenAI"])
        let catalog = [GeoGroup(id: "OPENAI", name: "OpenAI", topic: "AI tools"),
                       GeoGroup(id: "openai", name: "Alias", topic: "AI tools")]
        let rows = selection.rows(catalog: catalog, installed: ["openai"], selectedOnly: true)
        #expect(rows.map { $0.0.id } == ["OpenAI"])
        #expect(rows.first?.1 == .available)
        #expect(selection.matches(["OPENAI"]))
        selection.setMembership("openai", enabled: true)
        #expect(selection.selected == ["OpenAI"])
        selection.setMembership("OPENAI", enabled: false)
        #expect(selection.selected.isEmpty)
    }
}

extension GeoPairTests {
    @Test func descriptorBindsExactProfileAndPinnedPairAfterPublicationChanges() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let manager = f.manager()
        let store = GeoPairStore(manager: manager, approvedDownloads: [.geoip: [release], .geosite: [release]]) { _ in }
        let before = try await store.update(geoip: .download(release, Transport([Data("abc".utf8)])),
                                           geosite: .download(release, Transport([Data("abc".utf8)])))
        let profile = Data("fixture profile".utf8)
        let session = UUID()
        let descriptor = try await store.prepareDescriptor(session: session, hasActiveGeoRules: true, profile: profile,
                                                           validate: { config, ip, site in
            #expect(config == profile)
            #expect(ip == Data("abc".utf8) && site == ip)
        }, verifyReceiver: { descriptor in
            // The receiver follows the descriptor even after current.json changes.
            _ = try await store.update(geoip: .disable, geosite: .disable)
            let root = f.root
            let ip = try Data(contentsOf: root.appendingPathComponent(descriptor.geoIPHash).appendingPathComponent("geoip.dat"))
            let site = try Data(contentsOf: root.appendingPathComponent(descriptor.geoSiteHash).appendingPathComponent("geosite.dat"))
            guard descriptor.matches(version: before.manifest.id.uuidString, profile: profile, geoip: ip, geosite: site)
            else { throw Failure.injected }
        })
        let pin = try #require(descriptor)
        #expect(pin.version == before.manifest.id.uuidString)
        #expect(pin.geoIPHash == abcHash && pin.geoSiteHash == abcHash)
        let wire = try pin.optionData()
        let keys = try #require(JSONSerialization.jsonObject(with: wire) as? [String: String])
        #expect(Set(keys.keys) == ["version", "geoIPHash", "geoSiteHash", "profileHash"])
        #expect(try JSONDecoder().decode(GeoConnectionDescriptor.self, from: wire) == pin)
        #expect(!pin.matches(version: pin.version, profile: Data(), geoip: Data("abc".utf8), geosite: Data("abc".utf8)))
        #expect(!pin.matches(version: pin.version, profile: profile, geoip: Data("abc".utf8), geosite: Data("bad".utf8)))
        #expect(try await store.pinConnection(session: session, hasActiveGeoRules: true) == before)
        await store.releaseConnection(session: session)
        await #expect(throws: GeoUpdateError.missingDatabase(.geoip)) {
            try await store.pinConnection(session: session, hasActiveGeoRules: true)
        }
    }

    @Test func descriptorRequiresPairValidationAndReceiverProof() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { _ in }
        let session = UUID()
        let profile = Data("fixture profile".utf8)
        let inactive = try await store.prepareDescriptor(session: session, hasActiveGeoRules: false, profile: profile,
                                                        validate: { _, _, _ in Issue.record("Inactive rules validated") },
                                                        verifyReceiver: { _ in Issue.record("Inactive rules contacted receiver") })
        #expect(inactive == nil)
        let before = try await store.update(geoip: .download(release, Transport([Data("abc".utf8)])),
                                           geosite: .download(release, Transport([Data("abc".utf8)])))
        await #expect(throws: Failure.self) {
            try await store.prepareDescriptor(session: session, hasActiveGeoRules: true, profile: profile,
                                              validate: { _, _, _ in throw Failure.injected },
                                              verifyReceiver: { _ in Issue.record("Rejected profile reached receiver") })
        }
        await #expect(throws: Failure.self) {
            try await store.prepareDescriptor(session: session, hasActiveGeoRules: true, profile: profile,
                                              validate: { _, _, _ in },
                                              verifyReceiver: { _ in throw Failure.injected })
        }
        #expect(try await store.read() == before.manifest)
        _ = try await store.update(geoip: .disable, geosite: .disable)
        await #expect(throws: GeoUpdateError.missingDatabase(.geoip)) {
            try await store.pinConnection(session: session, hasActiveGeoRules: true)
        }
    }
}

extension GeoPairTests {
    @Test(arguments: [false, true])
    func previousProofCannotAcceptOrReleaseRepinnedSession(_ reject: Bool) async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { _ in }
        let old = try await store.update(geoip: .download(release, Transport([Data("abc".utf8)])),
                                         geosite: .download(release, Transport([Data("abc".utf8)])))
        let session = UUID()

        do {
            _ = try await store.prepareConnection(session: session, hasActiveGeoRules: true) { pending in
                await store.releaseConnection(session: session)
                let replacement = try await store.pinConnection(session: session, hasActiveGeoRules: true)
                #expect(replacement == pending)
                _ = try await store.update(geoip: .disable, geosite: .disable)
                if reject { throw Failure.injected }
            }
            Issue.record("The old proof returned a pin after the session was repinned")
        } catch Failure.injected {
            #expect(reject)
        } catch GeoUpdateError.superseded {
            #expect(!reject)
        }

        #expect(try await store.pinConnection(session: session, hasActiveGeoRules: true) == old)
        await store.releaseConnection(session: session)
    }
}

extension GeoPairTests {
    @Test func failedDescriptorPreparationPreservesExistingSessionPin() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        let release = GeoRelease(origin: .loyalsoldier, source: f.source, license: "fixture", version: "1")
        let store = GeoPairStore(manager: f.manager(), approvedDownloads: [.geoip: [release], .geosite: [release]]) { _ in }
        let old = try await store.update(geoip: .download(release, Transport([Data("abc".utf8)])),
                                         geosite: .download(release, Transport([Data("abc".utf8)])))
        let session = UUID()
        #expect(try await store.pinConnection(session: session, hasActiveGeoRules: true) == old)
        _ = try await store.update(geoip: .disable, geosite: .disable)
        await #expect(throws: Failure.self) {
            try await store.prepareDescriptor(session: session, hasActiveGeoRules: true, profile: Data("fixture".utf8),
                                              validate: { _, _, _ in throw Failure.injected },
                                              verifyReceiver: { _ in Issue.record("Invalid profile reached the receiver") })
        }
        #expect(try await store.pinConnection(session: session, hasActiveGeoRules: true) == old)
        await store.releaseConnection(session: session)
    }
}
