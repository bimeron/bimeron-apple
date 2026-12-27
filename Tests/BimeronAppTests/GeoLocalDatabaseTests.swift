import BimeronGeoData
import Foundation
import Testing
@testable import BimeronApp

@Test func localDatabaseReadsInstalledPairAndChecksExactFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("fixture")
    try Data("abc".utf8).write(to: input)
    let manager = GeoDataManager(cacheDirectory: root) { _, _ in }
    let store = GeoPairStore(manager: manager) { _ in }
    let source = GeoDataSource(provenance: "fixture", checksumProvenance: "test vector",
                               sha256: try manager.inventory(file: input, kind: .geoip).sha256)
    let release = GeoRelease(origin: .custom, source: source, license: "fixture", version: "1")
    let pair = try await store.update(geoip: .local(release, input), geosite: .local(release, input))
    let database = GeoLocalDatabase(store: store)
    let manifest = try #require(try await database.read())
    #expect(manifest == pair.manifest)
    try await database.checkCurrentFiles(manifest)
    let racingDatabase = GeoLocalDatabase(read: { try await store.read() }, checkFiles: { checked in
        _ = try await store.resolve(checked)
        _ = try await store.update(geoip: .keep, geosite: .keep)
    })
    await #expect(throws: GeoUpdateError.superseded) {
        try await racingDatabase.checkCurrentFiles(manifest)
    }
    let current = try #require(try await database.read())
    #expect(current.id != manifest.id)
    let cached = try #require(pair.files[.geosite]?.file)
    try Data("bad".utf8).write(to: cached)
    await #expect(throws: GeoDataError.checksumMismatch) {
        try await database.checkCurrentFiles(current)
    }
}

#if DEBUG
@MainActor
@Test func fixtureDatabaseImportsPairAndDisablesOneKind() async throws {
    let fixture = try GeoDatabaseFixture()
    let services = fixture.services
    let imported = try await fixture.importPair()
    #expect(imported.files.count == 2)
    let database = GeoLocalDatabase(store: services.store)
    try await database.checkCurrentFiles(imported.manifest)
    let remaining = try await services.store.update(geoip: .disable, geosite: .keep)
    #expect(remaining.manifest.geoip == nil)
    #expect(remaining.manifest.geosite == imported.manifest.geosite)
    #expect(services.session() == nil)
}
#endif

@Test func switchingGeoDataKindClearsPickerFilters() {
    var filters = GeoGroupFilters(topic: "AI tools", topicsExpanded: true,
                                  search: "openai", selectedOnly: true)
    filters.changeKind(from: .geosite, to: .geosite)
    #expect(filters.search == "openai")
    filters.changeKind(from: .geosite, to: .geoip)
    #expect(filters.topic == nil)
    #expect(!filters.topicsExpanded)
    #expect(filters.search.isEmpty)
    #expect(!filters.selectedOnly)
    let countries = GeoSuggestedCatalog.groups(for: .geoip)
    let rows = GeoSelection(kind: .geoip).rows(catalog: countries, installed: nil,
                                               topic: filters.topic, search: filters.search,
                                               selectedOnly: filters.selectedOnly)
    #expect(rows.count == countries.count)
}

@Test func explicitGeoCatalogRetryRecoversTheSameManifest() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = GeoPairStore(manager: GeoDataManager(cacheDirectory: root) { _, _ in }) { _ in }
    let manifest = try await store.update(geoip: .disable, geosite: .disable).manifest
    var retry = GeoCatalogRetry()
    let started = retry.begin(manifest, explicitRetry: false)
    #expect(started)
    let overlapping = retry.begin(manifest, explicitRetry: true)
    #expect(!overlapping)
    retry.finish()
    let backgroundRetry = retry.begin(manifest, explicitRetry: false)
    #expect(!backgroundRetry)
    let pickerRetry = retry.begin(manifest, explicitRetry: true)
    #expect(pickerRetry)
    retry.finish()
    let followingPoll = retry.begin(manifest, explicitRetry: false)
    #expect(!followingPoll)
}

@Test func geoGroupConfirmationRejectsClosedAndReopenedPicker() {
    let original = GeoSelection(kind: .geosite, selected: ["openai"])
    var draft = GeoSelectionDraft(original)
    draft.selection.selected.insert("anthropic")
    let pending = GeoGroupConfirmation(draft: draft)
    let reopened = GeoGroupConfirmation(draft: GeoSelectionDraft(original))

    #expect(pending.accepted(current: original, activeID: nil) == nil)
    #expect(pending.accepted(current: original, activeID: reopened.id) == nil)
    #expect(pending.accepted(current: GeoSelection(kind: .geoip), activeID: pending.id) == nil)
    #expect(pending.accepted(current: original, activeID: pending.id)?.selected == ["openai", "anthropic"])
}

#if DEBUG
@MainActor
@Test func fixtureDatabaseActionsPublishAndVerifyBothKinds() async throws {
    let fixture = try GeoDatabaseFixture(pauseDownload: {})
    let services = fixture.services
    let ip = try #require(try await services.perform(.download, for: .geoip))
    #expect(ip.manifest.geoip != nil)
    #expect(ip.manifest.geosite == nil)
    let pair = try #require(try await services.perform(.download, for: .geosite))
    #expect(pair.manifest.geoip == ip.manifest.geoip)
    #expect(pair.manifest.geosite != nil)
    let checked = try await services.perform(.verify, for: .geosite)
    #expect(checked == pair)
    let disabled = try #require(try await services.perform(.disable, for: .geoip))
    #expect(disabled.manifest.geoip == nil)
    #expect(disabled.manifest.geosite == pair.manifest.geosite)
    #expect(services.session() == nil)
}

@MainActor
@Test func cancelledFixtureDownloadKeepsPublishedPair() async throws {
    let (started, signalStarted) = AsyncStream<Void>.makeStream()
    let (paused, releasePause) = AsyncStream<Void>.makeStream()
    defer { releasePause.finish() }
    let fixture = try GeoDatabaseFixture {
        signalStarted.yield(())
        for await _ in paused {}
    }
    let services = fixture.services
    let before = try await fixture.importPair()
    let update = Task {
        defer { signalStarted.finish() }
        await #expect(throws: CancellationError.self) {
            try await services.perform(.download, for: .geoip)
        }
    }
    var events = started.makeAsyncIterator()
    let began = await events.next()
    try #require(began != nil)
    #expect(GeoDatabasesView.Action.cancel.cancelOperation(update))
    await update.value
    #expect(try await services.store.read() == before.manifest)
}
#endif


@Test func fixtureRoutingDoesNotReadNormalCatalog() async throws {
    #expect(try await GeoLocalDatabase.currentManifest(fixtureMode: true) == nil)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = GeoPairStore(manager: GeoDataManager(cacheDirectory: root) { _, _ in }) { _ in }
    let manifest = try await store.update(geoip: .disable, geosite: .disable).manifest
    #expect(try await GeoLocalDatabase.installedGroups(for: manifest, fixtureMode: true) == nil)
}
