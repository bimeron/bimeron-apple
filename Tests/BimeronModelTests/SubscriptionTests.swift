import Foundation
import Testing
@testable import BimeronModel

@Test func subscriptionRoutes() throws {
    for value in ["http://a.test", "https:///path", "https://u:p@a.test", "https://a.test/#", "https://a.test:65536"] {
        if let url = URL(string: value) {
            #expect(throws: SubscriptionFailure.invalidURL) { try SubscriptionRoute(url) }
        }
    }
    let url = URL(string: "https://A.test:443/private?token=a")!
    var route = try SubscriptionRoute(url)
    #expect(try route.follow(URL(string: "https://a.test")!) == nil)
    let pair = try route.follow(URL(string: "https://a.test:8443/secret")!)
    #expect(pair?.0 == "https://a.test")
    #expect(pair?.1 == "https://a.test:8443")
    for _ in 0..<3 { _ = try route.follow(url) }
    #expect(throws: SubscriptionFailure.tooManyRedirects) { try route.follow(url) }
}

@Test func subscriptionWakeAndRetry() throws {
    let now = Date(timeIntervalSince1970: 100)
    var schedule = SubscriptionSchedule()
    #expect(!schedule.isDue(at: .distantFuture))
    schedule.change(to: .sixHours, at: now)
    #expect(!schedule.isDue(at: now))
    #expect(schedule.isDue(at: now + 21601))
    for minutes in [5, 15, 30, 60, 60] {
        schedule.failed(.network, at: now)
        #expect(schedule.nextAttempt == now + Double(minutes * 60))
    }
    schedule.failed(.manualReview, at: now)
    schedule.change(to: .hourly, at: now)
    #expect(!schedule.isDue(at: .distantFuture))
    schedule.succeeded(at: now)
    #expect(schedule.nextAttempt == now + 3600)
    schedule.failed(.tls, at: now)
    #expect(schedule.nextAttempt == now + 300)
    schedule.failed(.cancelled, at: now + 300)
    #expect(!schedule.isDue(at: now + 301))
    #expect(schedule.nextAttempt == now + 3900)
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        if url.host == "target.invalid" { Issue.record("Contacted rejected target") }
        if url.path == "/redirect" {
            let target = URL(string: "https://target.invalid/private?token=hidden")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        if url.path == "/stall" { return }
        if url.path == "/tls" {
            client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted))
            return
        }
        let headers = url.path == "/known" ? ["Content-Length": "2"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        if url.path == "/large" { client?.urlProtocol(self, didLoad: Data(count: 4194304)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Test func subscriptionStream() async throws {
    func load(_ path: String, approve: SubscriptionDownload.Approval? = nil, short: Bool = false,
              progress: @escaping SubscriptionDownload.Progress = { _, _ in }) async throws -> Data {
        let url = URL(string: "https://fixture.invalid/" + path)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let download = try SubscriptionDownload(url: url, confirmedURL: url, approve: approve, progress: progress)
        return try await download.run(configuration: config, timeout: short || path == "stall" ? .milliseconds(50) : .seconds(5))
    }
    for path in ["known", "unknown"] {
        var count = 0
        let data = try await load(path, progress: { received, total in
            count = received
            #expect(total == (path == "known" ? 2 : nil))
        })
        #expect(count == 2)
        #expect(data == Data("ok".utf8))
    }
    for (path, expected) in [("large", SubscriptionFailure.tooLarge), ("stall", .timeout), ("tls", .tls), ("redirect", .manualReview)] {
        do { _ = try await load(path); Issue.record("Unexpected success") }
        catch { #expect(error as? SubscriptionFailure == expected) }
    }
    do {
        _ = try await load("redirect", approve: { from, to in
            #expect(from == "https://fixture.invalid")
            #expect(to == "https://target.invalid")
            return false
        })
        Issue.record("Unexpected redirect")
    } catch { #expect(error as? SubscriptionFailure == .denied) }
    do {
        _ = try await load("redirect", approve: { _, _ in
            try? await Task.sleep(for: .seconds(2))
            return true
        }, short: true)
        Issue.record("Accepted late approval")
    } catch { #expect(error as? SubscriptionFailure == .timeout) }
    let approved = URL(string: "https://fixture.invalid/list?token=first")!
    let changed = URL(string: "https://fixture.invalid/list?token=second")!
    #expect(throws: SubscriptionFailure.denied) {
        try SubscriptionDownload(url: changed, confirmedURL: approved, approve: nil, progress: { _, _ in })
    }
    var started = false
    let task = Task {
        try await load("redirect", approve: { _, _ in
            started = true
            do { try await Task.sleep(for: .seconds(10)) } catch { return false }
            return false
        })
    }
    let deadline = ContinuousClock.now + .seconds(1)
    while !started && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(started)
    task.cancel()
    do { _ = try await task.value; Issue.record("Unexpected success") }
    catch { #expect(error as? SubscriptionFailure == .cancelled) }
}

@Test func subscriptionReplacement() throws {
    let current = SubscriptionRefresh.Version(id: UUID())
    let key = Data("entry with remarks".utf8)
    let other = Data("entry with new remarks".utf8)
    func candidate(_ keys: [Data?]) throws -> SubscriptionRefresh {
        try SubscriptionRefresh(expected: current, bytes: Data("new".utf8), previousKey: key, inspectedKeys: keys)
    }
    #expect(throws: SubscriptionRefresh.Failure.unavailable) { try candidate([nil]) }
    #expect(try candidate([other]).selectedIndex == nil)
    #expect(try candidate([key, key]).selectedIndex == nil)
    #expect(try candidate([key]).selectedIndex == 0)
    let replacement = try candidate([nil, other, key])
    for live in [nil, SubscriptionRefresh.Version(id: current.id), SubscriptionRefresh.Version(id: UUID())] {
        #expect(throws: SubscriptionRefresh.Failure.stale) {
            try replacement.commit(current: live) { _, _, _ in Issue.record("Stale write") }
        }
    }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try key.write(to: file)
    #expect(throws: CocoaError.self) {
        try replacement.commit(current: current) { _, bytes, _ in
            try bytes.write(to: file.appending(path: "missing"), options: .atomic)
        }
    }
    #expect(try Data(contentsOf: file) == key)
    let next = try replacement.commit(current: current) { _, bytes, index in
        #expect(index == 2)
        try bytes.write(to: file, options: .atomic)
    }
    #expect(next.id == current.id && next.revision != current.revision)
    #expect(try Data(contentsOf: file) == replacement.bytes)
}

@Test(arguments: [5, 40])
func subscriptionFixtureTiming(count: Int) throws {
    struct Entry: Codable { let remarks: String, endpoint: String }
    let entries = (0..<count).map { Entry(remarks: "Fixture \($0)", endpoint: "fixture.invalid") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let bytes = try encoder.encode(entries)
    let key = try encoder.encode(entries[count - 1])
    let start = ContinuousClock.now
    let parsed = try JSONDecoder().decode([Entry].self, from: bytes)
    let keys = try parsed.map { try encoder.encode($0) }
    let inspected = ContinuousClock.now
    let update = try SubscriptionRefresh(expected: .init(id: UUID()), bytes: bytes,
                                         previousKey: key, inspectedKeys: keys)
    let rows = parsed.enumerated().map { ($0.element.remarks, $0.offset == update.selectedIndex) }
    let ready = ContinuousClock.now
    #expect(rows.count == count)
    #expect(rows.last?.1 == true)
    print("Fixture \(count): decode and keys \(inspected - start), selection and rows \(ready - inspected)")
}

@Test func subscriptionFullEntryIdentity() throws {
    func key(_ json: String) throws -> Data {
        try SubscriptionRefresh.entryKey(JSONSerialization.jsonObject(with: Data(json.utf8)))
    }
    let original = try key(#"{"remarks":" A ","outbounds":[{"tag":"a","protocol":"freedom"}]}"#)
    #expect(try key(#"{"outbounds":[{"protocol":"freedom","tag":"a"}],"remarks":" A "}"#) == original)
    #expect(try key(#"{"remarks":"A","outbounds":[{"tag":"a","protocol":"freedom"}]}"#) != original)
    #expect(try key(#"{"remarks":" A ","outbounds":[{"tag":"b","protocol":"freedom"}]}"#) != original)
    #expect(throws: SubscriptionRefresh.Failure.unavailable) { try key("[]") }
}

@Test func subscriptionStoreLifecycle() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let now = Date()
    var metadata = try SubscriptionMetadata(url: URL(string: "https://fixture.invalid/list")!)
    metadata.schedule.change(to: .hourly, at: now)
    let entry = #"{"remarks":" A ","dns":{"servers":["https://dns.invalid"]},"outbounds":[{"protocol":"freedom"}]}"#
    let object = Data(entry.utf8)
    let list = Data("[null,\(entry)]".utf8)
    let first = try await store.refresh(object, name: "Fixture", metadata: metadata, at: now)
    let cancelled = Task { [metadata] in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await store.refresh(list, name: first.name, metadata: metadata, replacing: first, at: now)
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try await store.load(first.id, inspect: LocalXrayCatalog.inspect).source.bytes == object)
    let unrelated = try SubscriptionMetadata(url: URL(string: "https://other.invalid/new")!)
    let second = try await store.refresh(list, name: first.name, metadata: unrelated, replacing: first, at: now)
    #expect(second.subscription == metadata)
    #expect(second.source.selection?.index == 1)
    await #expect(throws: LocalXraySource.Failure.unavailable) {
        try await store.select(0, in: second)
    }
    let selected = try await store.select(1, in: second)
    let loaded = try await store.load(first.id, inspect: LocalXrayCatalog.inspect)
    #expect(loaded.subscription == metadata)
    #expect(loaded.source.selection?.index == 1)
    let clone = try await store.clone(loaded, name: "Copy")
    #expect(clone.subscription == nil && clone.source.origin == .text && clone.id != first.id)
    func replace(_ data: Data, _ snapshot: LocalXrayStore.Snapshot) async throws -> LocalXrayStore.Snapshot {
        try await store.refresh(data, name: first.name, metadata: metadata, replacing: snapshot, at: now)
    }
    await #expect(throws: LocalXraySource.Failure.stale) { try await replace(object, second) }
    await #expect(throws: SubscriptionRefresh.Failure.unavailable) { try await replace(Data("[null]".utf8), selected) }
    let manager = FileManager.default
    do {
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        await #expect(throws: CocoaError.self) { try await replace(object, selected) }
    }
    let unchanged = try await store.load(first.id, inspect: LocalXrayCatalog.inspect)
    #expect(unchanged.source.bytes == list)
    let duplicate = try await replace(Data("[\(entry),\(entry)]".utf8), selected)
    #expect(duplicate.source.selection == nil)
    let single = try await replace(object, duplicate)
    #expect(!single.source.isGroup)
    #expect(single.source.selection == nil)
    #expect(try await store.load(single.id, inspect: LocalXrayCatalog.inspect).source.selection == nil)
    let matchingSingle = try await replace(object, try await store.select(0, in: single))
    #expect(matchingSingle.source.selection?.index == 0)
    let scheduled = try await store.changeInterval(.daily, in: matchingSingle, at: now)
    #expect(scheduled.source.bytes == matchingSingle.source.bytes)
    #expect(scheduled.subscription?.schedule.nextAttempt == now + 86400)
    let retry = try await store.recordFailure(.cancelled, in: scheduled, at: now + 86400)
    #expect(retry.subscription?.schedule.nextAttempt == now + 172800)
    let edited = try await store.changeSubscriptionURL(to: unrelated.url, in: retry, at: now)
    #expect(edited.source.bytes == retry.source.bytes)
    #expect(edited.subscription?.schedule.needsReview == true)
    #expect(edited.subscription?.schedule.isDue(at: .distantFuture) == false)
    try await store.remove(edited)
    await #expect(throws: (any Error).self) { try await replace(list, edited) }
    #expect(!FileManager.default.fileExists(atPath: directory.appending(path: first.id.uuidString + ".xray").path))
}
