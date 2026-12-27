import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

private let subscriptionEntry = #"{"remarks":" Selected ","dns":{"servers":["https://dns.invalid"]},"outbounds":[{"protocol":"freedom"}]}"#

@MainActor
private final class SubscriptionFixtureState {
    var payload: Data
    var calls = 0
    var downloadWasCancelled = false
    var delayed: CheckedContinuation<Data, Never>?

    init(payload: Data) { self.payload = payload }
}

@MainActor
@Test func subscriptionControllerRunsWithoutWindow() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let past = Date().addingTimeInterval(-7200)
    var schedule = SubscriptionSchedule()
    schedule.change(to: .hourly, at: past)
    let url = URL(string: "https://fixture.invalid/list")!
    let metadata = try SubscriptionMetadata(url: url, schedule: schedule)
    let original = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture", metadata: metadata, at: past)
    let fixture = SubscriptionFixtureState(payload: Data("[null, /* fixture */ \(subscriptionEntry)]".utf8))
    let controller = SubscriptionController { requested, confirmed, approval, _ in
        fixture.calls += 1
        #expect(requested == url && confirmed == url && approval == nil)
        return fixture.payload
    }
    await controller.runDue(in: store, at: Date())
    let loaded = try await store.load(original.id, inspect: LocalXrayCatalog.inspect)
    #expect(controller.menuRows.map(\.id) == [original.id])
    #expect(loaded.source.selection?.index == 1)
    #expect(fixture.calls == 1)
    for malformed in [Data([0xff]), Data("{".utf8), Data("[]".utf8),
                      Data(repeating: 0x20, count: LocalXraySource.byteLimit + 1)] {
        fixture.payload = malformed
        let due = try await store.changeInterval(.hourly, in: try await store.load(original.id, inspect: LocalXrayCatalog.inspect), at: past)
        let now = Date()
        await controller.runDue(in: store, at: now)
        let after = try await LocalXrayStore(directory: directory).load(due.id, inspect: LocalXrayCatalog.inspect)
        #expect(after.source.bytes == loaded.source.bytes)
        #expect(after.source.selection?.index == 1)
        let retry = try #require(after.subscription?.schedule.nextAttempt)
        #expect(retry >= now + 300 && retry < now + 310)
    }
    #expect(fixture.calls == 5)
}

@MainActor
@Test func subscriptionControllerCancelsAfterDownloadBeforeCommit() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let metadata = try SubscriptionMetadata(url: url)
    let original = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture", metadata: metadata, at: Date())
    let controller = SubscriptionController { _, _, _, _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return Data("[null,\(subscriptionEntry)]".utf8)
    }
    let task = Task { try await controller.refresh(original, store: store, confirmedURL: url) }
    await #expect(throws: CancellationError.self) { try await task.value }
    let current = try await store.load(original.id, inspect: LocalXrayCatalog.inspect)
    #expect(current.source.bytes == original.source.bytes)
    #expect(current.source.selection == original.source.selection)
}

@MainActor
@Test func subscriptionImportRequiresSingleUseConfirmation() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let payload = Data("[null,\(subscriptionEntry)]".utf8)
    let controller = SubscriptionController { _, _, _, _ in payload }

    let discarded = UUID()
    let first = try await controller.prepareImport(id: discarded, name: "Discarded", url: url, approve: nil) { _, _ in }
    #expect(first.entries.count == 2 && first.usableCount == 1)
    #expect(first.entries.first?.rejectionCode != nil)
    #expect(try await store.rows().isEmpty)
    #expect(controller.menuRows.isEmpty)
    controller.discardImport(id: discarded)
    await #expect(throws: SubscriptionRefresh.Failure.stale) {
        try await controller.confirmImport(id: discarded, in: store)
    }

    let accepted = UUID()
    _ = try await controller.prepareImport(id: accepted, name: "Accepted", url: url, approve: nil) { _, _ in }
    #expect(try await store.rows().isEmpty)
    try await controller.confirmImport(id: accepted, in: store)
    #expect(try await store.rows().map(\.name) == ["Accepted"])
    #expect(controller.menuRows.map(\.name) == ["Accepted"])
    await #expect(throws: SubscriptionRefresh.Failure.stale) {
        try await controller.confirmImport(id: accepted, in: store)
    }
}

@MainActor
@Test func subscriptionImportRejectsLateDownloadFromSupersededAttempt() async throws {
    let oldURL = URL(string: "https://fixture.invalid/old")!
    let newURL = URL(string: "https://fixture.invalid/new")!
    let payload = Data(subscriptionEntry.utf8)
    let (started, signal) = AsyncStream<Void>.makeStream()
    let fixture = SubscriptionFixtureState(payload: Data())
    let controller = SubscriptionController { url, _, _, _ in
        if url == oldURL {
            return await withCheckedContinuation {
                fixture.delayed = $0
                signal.yield(())
            }
        }
        return payload
    }

    let oldID = UUID()
    let old = Task {
        try await controller.prepareImport(id: oldID, name: "Old", url: oldURL, approve: nil) { _, _ in }
    }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    controller.discardImport(id: oldID)
    let newID = UUID()
    let current = try await controller.prepareImport(id: newID, name: "New", url: newURL, approve: nil) { _, _ in }
    fixture.delayed?.resume(returning: payload)
    fixture.delayed = nil
    await #expect(throws: SubscriptionRefresh.Failure.stale) { try await old.value }
    #expect(current.id == newID)
}

@MainActor
@Test func subscriptionURLEditRejectsLateRefreshAndHidesOldSuccess() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let oldURL = URL(string: "https://fixture.invalid/old")!
    let newURL = URL(string: "https://fixture.invalid/new")!
    let old = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture",
                                      metadata: SubscriptionMetadata(url: oldURL), at: Date())
    let notice = SubscriptionView.RefreshNotice(url: oldURL, version: old.source.version, message: "Success")
    #expect(notice.matches(old, draft: oldURL.absoluteString))
    #expect(!notice.matches(old, draft: newURL.absoluteString))

    let (started, signal) = AsyncStream<Void>.makeStream()
    let fixture = SubscriptionFixtureState(payload: Data())
    let controller = SubscriptionController { _, _, _, _ in
        await withCheckedContinuation {
            fixture.delayed = $0
            signal.yield(())
        }
    }
    let refresh = Task { try await controller.refresh(old, store: store, confirmedURL: oldURL) }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    let edited = try await store.changeSubscriptionURL(to: newURL, in: old, at: Date())
    fixture.delayed?.resume(returning: Data(subscriptionEntry.utf8))
    fixture.delayed = nil
    await #expect(throws: LocalXraySource.Failure.stale) { try await refresh.value }
    #expect(!notice.matches(edited, draft: newURL.absoluteString))
    let final = try await store.load(old.id, inspect: LocalXrayCatalog.inspect)
    #expect(final.subscription?.url == newURL)
    #expect(final.source.selection == old.source.selection)
}

@MainActor
@Test func subscriptionRefreshReportsMissingSelection() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let metadata = try SubscriptionMetadata(url: url)
    let old = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture", metadata: metadata, at: Date())
    let changed = subscriptionEntry.replacingOccurrences(of: " Selected ", with: "Replacement")
    let controller = SubscriptionController { _, _, _, _ in Data("[\(changed)]".utf8) }
    let latest = try await controller.refresh(old, store: store, confirmedURL: url)
    #expect(old.source.selection != nil)
    #expect(latest.source.selection == nil)
    #expect(try await store.load(old.id, inspect: LocalXrayCatalog.inspect).source.selection == nil)
}

@MainActor
@Test func subscriptionRejectionMessagesUseOnlyKnownCodes() {
    #expect(SubscriptionView.rejectionMessage(for: "entry_invalid") == "Invalid Xray profile configuration.")
    #expect(SubscriptionView.rejectionMessage(for: "source_limit_exceeded").contains("64 KiB"))
    #expect(SubscriptionView.rejectionMessage(for: "unsupported_xray_feature").contains("outbound protocol"))
    #expect(SubscriptionView.rejectionMessage(for: "unknown: https://example.invalid/private") == "Profile unavailable")
}

@MainActor
@Test(arguments: [true, false])
func subscriptionBackgroundCancellationOrRemovalRejectsLateResponse(cancel: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let past = Date().addingTimeInterval(-7200)
    var schedule = SubscriptionSchedule()
    schedule.change(to: .hourly, at: past)
    let original = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture",
                                           metadata: SubscriptionMetadata(url: url, schedule: schedule), at: past)
    let fixture = SubscriptionFixtureState(payload: Data("[null,\(subscriptionEntry)]".utf8))
    let (started, signal) = AsyncStream<Void>.makeStream()
    let controller = SubscriptionController { _, _, _, _ in
        let payload = await withCheckedContinuation {
            fixture.delayed = $0
            signal.yield(())
        }
        fixture.downloadWasCancelled = Task.isCancelled
        return payload
    }

    let refresh = controller.enqueueDue(in: store, at: Date())
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    #expect(controller.menuRows.map(\.id) == [original.id])
    if cancel {
        controller.stop()
    } else {
        try await controller.remove(original, in: store)
        #expect(controller.menuRows.isEmpty)
    }
    fixture.delayed?.resume(returning: fixture.payload)
    fixture.delayed = nil
    await refresh.value
    #expect(fixture.downloadWasCancelled)

    if cancel {
        let retained = try await store.load(original.id, inspect: LocalXrayCatalog.inspect)
        #expect(retained.source.bytes == original.source.bytes)
        #expect(retained.source.selection == original.source.selection)
        #expect(retained.subscription == original.subscription)
    } else {
        #expect(try await store.rows().isEmpty)
        #expect(controller.menuRows.isEmpty)
    }
}

@MainActor
@Test func subscriptionStopAtValidationDoesNotCommit() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let original = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture",
                                           metadata: SubscriptionMetadata(url: url), at: Date())
    let controller = SubscriptionController { _, _, _, _ in Data("[null,\(subscriptionEntry)]".utf8) }

    await #expect(throws: CancellationError.self) {
        try await controller.refresh(original, store: store, confirmedURL: url, validating: {
            controller.stop()
        })
    }

    let retained = try await store.load(original.id, inspect: LocalXrayCatalog.inspect)
    #expect(retained.source.bytes == original.source.bytes)
    #expect(retained.source.selection == original.source.selection)
    #expect(retained.subscription == original.subscription)
}

@MainActor
@Test(arguments: [true, false])
func subscriptionDueQueueSkipsSourceRemovedOrEditedDuringEarlierDownload(remove: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let firstURL = URL(string: "https://first.invalid/list")!
    let secondURL = URL(string: "https://second.invalid/list")!
    let updatedURL = URL(string: "https://updated.invalid/list")!
    let past = Date().addingTimeInterval(-7200)
    var schedule = SubscriptionSchedule()
    schedule.change(to: .hourly, at: past)
    let bytes = Data(subscriptionEntry.utf8)
    _ = try await store.refresh(bytes, name: "A", metadata: SubscriptionMetadata(url: firstURL, schedule: schedule), at: past)
    let second = try await store.refresh(bytes, name: "B", metadata: SubscriptionMetadata(url: secondURL, schedule: schedule), at: past)
    let now = Date()
    #expect(try await store.dueSubscriptions(at: now).map(\.name) == ["A", "B"])

    let fixture = SubscriptionFixtureState(payload: bytes)
    let (started, signal) = AsyncStream<Void>.makeStream()
    let controller = SubscriptionController { requested, _, _, _ in
        fixture.calls += 1
        guard requested == firstURL else {
            Issue.record("Unexpected request for a stale source")
            throw SubscriptionFailure.network
        }
        return await withCheckedContinuation {
            fixture.delayed = $0
            signal.yield(())
        }
    }

    let refresh = controller.enqueueDue(in: store, at: now)
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    if remove {
        try await controller.remove(second, in: store)
    } else {
        _ = try await store.changeSubscriptionURL(to: updatedURL, in: second, at: now)
    }
    fixture.delayed?.resume(returning: fixture.payload)
    fixture.delayed = nil
    await refresh.value

    #expect(fixture.calls == 1)
    if remove {
        #expect(try await store.rows().map(\.name) == ["A"])
    } else {
        let retained = try await store.load(second.id, inspect: LocalXrayCatalog.inspect)
        #expect(retained.subscription?.url == updatedURL)
        #expect(retained.subscription?.schedule.needsReview == true)
    }
}

@MainActor
@Test func subscriptionRefreshReportsTransferThenValidationAndKeepsSelection() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let original = try await store.refresh(Data(subscriptionEntry.utf8), name: "Fixture",
                                           metadata: SubscriptionMetadata(url: url), at: Date())
    let replacement = Data("[null,\(subscriptionEntry)]".utf8)
    let controller = SubscriptionController { _, _, _, progress in
        progress(0, nil)
        progress(replacement.count, replacement.count)
        return replacement
    }
    var phases: [SubscriptionView.TransferPhase] = []
    let latest = try await controller.refresh(original, store: store, confirmedURL: url, validating: {
        phases.append(.validating)
    }) { received, total in
        phases.append(.downloading(received: received, total: total))
    }

    #expect(phases == [.downloading(received: 0, total: nil),
                       .downloading(received: replacement.count, total: replacement.count), .validating])
    #expect(phases.last?.progress.total == nil)
    #expect(latest.source.selection?.index == 1)
    #expect(try await store.load(latest.id, inspect: LocalXrayCatalog.inspect).source.selection?.index == 1)
}

@MainActor
@Test func subscriptionBackgroundSuccessIsSignalledWithoutContentChanges() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list")!
    let now = Date()
    let past = now.addingTimeInterval(-7200)
    var schedule = SubscriptionSchedule()
    schedule.change(to: .hourly, at: past)
    let bytes = Data(subscriptionEntry.utf8)
    let original = try await store.refresh(bytes, name: "Fixture",
                                           metadata: SubscriptionMetadata(url: url, schedule: schedule), at: past)
    let fixture = SubscriptionFixtureState(payload: Data("{".utf8))
    let controller = SubscriptionController { _, _, _, _ in fixture.payload }

    await controller.runDue(in: store, at: now)
    #expect(controller.successfulRefreshes[original.id] == nil)
    let failed = try await store.load(original.id, inspect: LocalXrayCatalog.inspect)
    let retry = try #require(failed.subscription?.schedule.nextAttempt)
    fixture.payload = bytes
    await controller.runDue(in: store, at: retry)
    let updated = try await store.load(original.id, inspect: LocalXrayCatalog.inspect)
    #expect(controller.successfulRefreshes[original.id] != nil)
    #expect(updated.source.version == original.source.version)
    #expect(updated.subscription?.url == original.subscription?.url)
}

@MainActor
@Test func subscriptionDisplayNameDoesNotExposeSourceURL() {
    #expect(LocalXrayView.displayName("https://fixture.invalid/list?token=fixture") == "Xray")
    #expect(LocalXrayView.displayName("Profile https://fixture.invalid/list?token=fixture") == "Xray")
    #expect(LocalXrayView.displayName("Cedar: HTTPS://other.invalid/private plus text") == "Xray")
    #expect(LocalXrayView.displayName("Alias (hTtP://other.invalid/path?q=fixture)") == "Xray")
    #expect(LocalXrayView.displayName("Cedar") == "Cedar")
}

@MainActor
@Test func subscriptionGroupsListShowsSelectionAndKeepsLocalSourcesSeparate() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let url = URL(string: "https://fixture.invalid/list?token=fixture")!
    let metadata = try SubscriptionMetadata(url: url)
    let bytes = Data("[\(subscriptionEntry),null]".utf8)
    let snapshot = try await store.refresh(bytes, name: "Atlas", metadata: metadata, at: Date())
    let clone = try await store.clone(snapshot, name: "Local copy")
    let initial = try await SubscriptionGroupRow.load(from: store)
    #expect(initial.map(\.id) == [snapshot.id])
    #expect(!initial.contains { $0.id == clone.id })
    #expect(initial.first?.selectedName == nil)
    #expect(initial.first?.canOpen == true)

    let selected = try await store.select(0, in: snapshot)
    let afterSelection = try await SubscriptionGroupRow.load(from: store)
    #expect(afterSelection.first?.selectedName == "Selected")
    #expect(afterSelection.first?.reason == nil)

    let noUsable = try LocalXraySource(origin: .https, bytes: Data("[null]".utf8), inspect: LocalXrayCatalog.inspect)
    let unavailable = try await store.save(name: url.absoluteString, source: noUsable, subscription: metadata)
    let rows = try await SubscriptionGroupRow.load(from: store)
    let unavailableRow = try #require(rows.first { $0.id == unavailable.id })
    #expect(unavailableRow.name == "Xray")
    #expect(unavailableRow.reason == "No usable profiles in this subscription.")
    #expect(unavailableRow.canOpen)
    try await store.remove(selected)
    #expect(try await SubscriptionGroupRow.load(from: store).map(\.id) == [unavailable.id])
}

@MainActor
@Test func subscriptionGroupSelectionUpdatesOnlyItsSourceSubtitle() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let cedar = subscriptionEntry.replacingOccurrences(of: " Selected ", with: "Cedar")
    let delta = subscriptionEntry.replacingOccurrences(of: " Selected ", with: "Delta")
    let metadata = try SubscriptionMetadata(url: URL(string: "https://fixture.invalid/list")!)
    let bytes = Data("[\(cedar),\(delta),null]".utf8)
    let atlas = try await store.refresh(bytes, name: "Atlas", metadata: metadata, at: Date())
    let beacon = try await store.refresh(bytes, name: "Beacon", metadata: metadata, at: Date())
    let selected = try await store.select(1, in: atlas)
    await #expect(throws: LocalXraySource.Failure.unavailable) {
        try await store.select(2, in: selected)
    }

    let rows = try await SubscriptionGroupRow.load(from: store)
    #expect(rows.map(\.id) == [atlas.id, beacon.id])
    #expect(rows.first?.selectedName == "Delta")
    #expect(rows.last?.selectedName == nil)
    try await store.remove(selected)
    await #expect(throws: LocalXraySource.Failure.invalidFile) {
        try await store.select(0, in: selected)
    }
    #expect(try await SubscriptionGroupRow.load(from: store).map(\.id) == [beacon.id])
}

@MainActor
@Test func subscriptionGroupUsesActualProtocolsAndSkipsRejectedEntriesOnArrows() {
    let source = Data("""
    [
      {"outbounds":[{"protocol":"vless"}]},
      null,
      {"outbounds":[{"protocol":"shadowsocks"},{"protocol":"freedom"},{"protocol":"shadowsocks"}]},
      {"outbounds":[{"protocol":"untrusted-display-value"}]}
    ]
    """.utf8)
    #expect(SubscriptionGroupContents.profileProtocols(in: source) == ["VLESS", nil, "Freedom + Shadowsocks", nil])
    #expect(SubscriptionGroupContents.nextEntry(in: [0, 2], from: 0, offset: 1) == 2)
    #expect(SubscriptionGroupContents.nextEntry(in: [0, 2], from: 2, offset: -1) == 0)
    #expect(SubscriptionGroupContents.nextEntry(in: [0, 2], from: 2, offset: 1) == 2)
}
