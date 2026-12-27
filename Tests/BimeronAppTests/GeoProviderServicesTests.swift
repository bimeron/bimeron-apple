import BimeronGeoData
import BimeronCoreCLI
import CryptoKit
import Foundation
import Testing
@testable import BimeronApp

private actor GeoHTTPBody: GeoDataTransport {
    var data: Data?

    init(_ text: String) { data = Data(text.utf8) }
    init(_ bytes: Data) { data = bytes }

    func nextChunk(maxBytes: Int) async throws -> Data? {
        defer { data = nil }
        return data
    }
}

private struct GeoTestMetadata: Encodable {
    struct Asset: Encodable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let assets: [Asset]
}

private func geoMetadata(tag: String = "v1", encoded: String? = nil,
                         duplicate: Bool = false, wrongURL: Bool = false) throws -> Data {
    let base = "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/\(encoded ?? tag)/"
    var assets = ["geoip.dat", "geoip.dat.sha256sum", "geosite.dat", "geosite.dat.sha256sum"].map {
        GeoTestMetadata.Asset(name: $0, browser_download_url: base + $0)
    }
    if duplicate { assets.append(assets[0]) }
    if wrongURL { assets[0] = .init(name: "geoip.dat", browser_download_url: base + "%67eoip.dat") }
    return try JSONEncoder().encode(GeoTestMetadata(tag_name: tag, assets: assets))
}

@MainActor
@Test func providerActionsPublishOneVersionOnlyAfterValidation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let provider = GeoReleaseProvider { url, limit in
        if url.host == "api.github.com" {
            #expect(limit == 1_048_576)
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata(tag: "v1+local", encoded: "v1%2Blocal")))
        }
        #expect(url.absoluteString.contains("/download/v1%2Blocal/"))
        if url.pathExtension == "sha256sum" {
            #expect(limit == 4096)
            let filename = url.deletingPathExtension().lastPathComponent
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody("\(hash.uppercased()) *\(filename)\n"))
        }
        #expect(limit == GeoDataManager.maximumBytes)
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody("abc"))
    }
    let pair = try await provider.release()
    let blocked = GeoDatabaseServices.providerFixture(cache: root, provider: provider, pair: pair) { _, kind in
        if kind == .geosite { throw GeoDataError.invalidSource }
    }
    await #expect(throws: GeoDataError.invalidSource) {
        try await blocked.perform(.download, for: .geoip)
    }
    #expect(try await blocked.store.read() == nil)
    let accepted = GeoDatabaseServices.providerFixture(cache: root, provider: provider, pair: pair) { file, _ in
        guard try Data(contentsOf: file) == Data("abc".utf8) else { throw GeoDataError.invalidSource }
    }
    let update = try #require(try await accepted.perform(.download, for: .geosite))
    #expect(update.manifest.geoip?.release.version == "v1+local")
    #expect(update.manifest.geosite?.release.version == "v1+local")
}

@Test(arguments: [
    "http://github.com/x", "https://github.com:444/x", "https://user@github.com/x",
    "https://github.com/x#fragment", "https://example.com/x"
])
func geoProviderRejectsUntrustedRedirect(_ location: String) async {
    let provider = GeoReleaseProvider { url, _ in
        #expect(url.host == "api.github.com")
        return GeoHTTPResponse(status: 302, location: location, body: GeoHTTPBody(""))
    }
    await #expect(throws: GeoDataError.invalidSource) { try await provider.release() }
}

@Test(arguments: ["latest", "LATEST", "../v1", "v1/v2", "v1\\v2", ".", ".."])
func geoProviderRejectsUnsafeTag(_ tag: String) async {
    let provider = GeoReleaseProvider { url, _ in
        #expect(url.host == "api.github.com")
        let data = try geoMetadata(tag: tag)
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody(String(decoding: data, as: UTF8.self)))
    }
    await #expect(throws: GeoDataError.invalidSource) { try await provider.release() }
}

@Test(arguments: [" abc", "  geosite.dat", " *GeoIP.dat", "\t geoip.dat"])
func geoProviderRejectsInvalidChecksumLine(_ tail: String) async {
    let provider = GeoReleaseProvider { url, _ in
        if url.host == "api.github.com" {
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata()))
        }
        let line = String(repeating: "a", count: 64) + tail + "\n"
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody(line))
    }
    await #expect(throws: GeoDataError.invalidSource) { try await provider.release() }
}

@Test func geoProviderFollowsAtMostFiveRedirects() async {
    let provider = GeoReleaseProvider { url, _ in
        let index = Int(url.lastPathComponent) ?? 0
        #expect(index <= 5)
        return GeoHTTPResponse(status: 302, location: "https://github.com/\(index + 1)", body: GeoHTTPBody(""))
    }
    await #expect(throws: GeoDataError.invalidSource) { try await provider.release() }
}

@Test(arguments: [true, false])
func geoProviderRejectsDuplicateOrNoncanonicalAsset(_ duplicate: Bool) async {
    let provider = GeoReleaseProvider { url, _ in
        #expect(url.host == "api.github.com")
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata(duplicate: duplicate, wrongURL: !duplicate)))
    }
    await #expect(throws: GeoDataError.invalidSource) { try await provider.release() }
}

@Test(arguments: ["v2", "v10"])
func geoProviderSkipsEqualAndOlderTags(_ known: String) async {
    let provider = GeoReleaseProvider { url, _ in
        #expect(url.host == "api.github.com")
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata(tag: "v2")))
    }
    await #expect(throws: GeoReleaseProviderError.notNewer) { try await provider.release(knownTag: known) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BIMERON_A11_GEO_CLI"] != nil))
@MainActor
func syntheticGeoPairPublishesThroughFinalCoreCLI() async throws {
    let executable = try #require(ProcessInfo.processInfo.environment["BIMERON_A11_GEO_CLI"])
    let cli = CoreCLI(executableURL: URL(fileURLWithPath: executable))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    // Same GeoIP ZZ and GeoSite TEST records as the Core GeoData fixture.
    let ip = Data([10, 14, 10, 2, 90, 90, 18, 8, 10, 4, 203, 0, 113, 0, 16, 24])
    let site = Data([10, 23, 10, 4, 84, 69, 83, 84, 18, 15, 8, 2, 18, 11] + Array("example.org".utf8))
    let provider = GeoReleaseProvider { url, _ in
        if url.host == "api.github.com" {
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata()))
        }
        let bytes = url.lastPathComponent.hasPrefix("geoip") ? ip : site
        if url.pathExtension == "sha256sum" {
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            let name = url.deletingPathExtension().lastPathComponent
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody("\(hash)  \(name)\n"))
        }
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody(bytes))
    }
    let pair = try await provider.release()
    let services = GeoDatabaseServices.providerFixture(cache: root, provider: provider, pair: pair) { file, kind in
        let groups = try await cli.geoDataGroups(kind: kind.rawValue, fileURL: file)
        try #require(groups == (kind == .geoip ? ["zz"] : ["test"]))
    }
    let published = try #require(try await services.perform(.download, for: .geoip))
    #expect(published.manifest.geoip?.release.version == "v1")
    #expect(published.manifest.geosite?.release.version == "v1")
    #expect(try await services.store.read() == published.manifest)
}

@MainActor
@Test(arguments: GeoDataKind.allCases)
func providerRejectsEmptyGroupsBeforeReplacingManifest(_ emptyKind: GeoDataKind) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let provider = GeoReleaseProvider { url, _ in
        if url.host == "api.github.com" {
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata()))
        }
        if url.pathExtension == "sha256sum" {
            let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            return GeoHTTPResponse(status: 200, body: GeoHTTPBody("\(hash)  \(url.deletingPathExtension().lastPathComponent)"))
        }
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody("abc"))
    }
    let pair = try await provider.release()
    let services = GeoDatabaseServices.providerFixture(
        cache: root, provider: provider, pair: pair,
        validate: GeoDatabaseServices.nonemptyGroupValidator { _, kind in kind == emptyKind ? [] : ["fixture"] }
    )
    let original = try await services.store.update(geoip: .disable, geosite: .disable).manifest
    await #expect(throws: GeoDataError.invalidSource) {
        try await services.perform(.download, for: .geoip)
    }
    #expect(try await services.store.read() == original)
}

private final class GeoSyntheticURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let status: Int
        let headers: [String: String]
        let payload: Data
        switch url.path {
        case "/redirect":
            status = 302
            headers = ["Location": "https://github.com/never-follow"]
            payload = Data()
        case "/declared":
            status = 200
            headers = ["Content-Length": "50"]
            payload = Data()
        case "/large":
            status = 200
            headers = [:]
            payload = Data(repeating: 0xA5, count: 2 * GeoDataManager.chunkBytes + 17)
        case "/body":
            status = 200
            headers = [:]
            payload = Data("abcd".utf8)
        default:
            Issue.record("Unexpected synthetic request: \(url.path)")
            client.urlProtocol(self, didFailWithError: GeoDataError.invalidSource)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !payload.isEmpty { client.urlProtocol(self, didLoad: payload) }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Test func geoURLSessionReturnsRedirectWithoutFollowingIt() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [GeoSyntheticURLProtocol.self]
    let http = GeoURLSessionHTTP(configuration: configuration)
    let reply = try await http.response(url: URL(string: "https://github.com/redirect")!, limit: 3)
    #expect(reply.status == 302)
    #expect(reply.location == "https://github.com/never-follow")
}

@Test func geoURLSessionRedirectDelegateDeclinesAutomaticFollow() async throws {
    let source = try #require(URL(string: "https://github.com/redirect"))
    let target = try #require(URL(string: "https://github.com/never-follow"))
    let response = try #require(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil,
                                               headerFields: ["Location": target.absoluteString]))
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let task = session.dataTask(with: source)
    let follow: URLRequest? = await withCheckedContinuation { continuation in
        NoGeoRedirect().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                  newRequest: URLRequest(url: target)) { continuation.resume(returning: $0) }
    }
    #expect(follow == nil)
}

@Test func geoURLSessionChecksDeclaredAndStreamedLength() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [GeoSyntheticURLProtocol.self]
    let http = GeoURLSessionHTTP(configuration: configuration)
    await #expect(throws: GeoDataError.invalidSize) {
        try await http.response(url: URL(string: "https://github.com/declared")!, limit: 3)
    }
    let reply = try await http.response(url: URL(string: "https://github.com/body")!, limit: 3)
    let first = try await reply.body.nextChunk(maxBytes: 2)
    #expect(first == Data("ab".utf8))
    await #expect(throws: GeoDataError.invalidSize) { try await reply.body.nextChunk(maxBytes: 3) }
}

@Test func geoURLSessionReadsLargeSyntheticBodyInBoundedBlocks() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [GeoSyntheticURLProtocol.self]
    let http = GeoURLSessionHTTP(configuration: configuration)
    let size = 2 * GeoDataManager.chunkBytes + 17
    let response = try await http.response(url: URL(string: "https://github.com/large")!, limit: size)
    var lengths: [Int] = []
    while let chunk = try await response.body.nextChunk(maxBytes: size) {
        lengths.append(chunk.count)
        #expect(chunk.allSatisfy { $0 == 0xA5 })
    }
    #expect(lengths == [GeoDataManager.chunkBytes, GeoDataManager.chunkBytes, 17])
}

private func autoGeoResponse(_ url: URL, tag: String = "v2") throws -> GeoHTTPResponse {
    if url.host == "api.github.com" {
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody(try geoMetadata(tag: tag)))
    }
    let bytes = Data("def".utf8)
    if url.pathExtension == "sha256sum" {
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return GeoHTTPResponse(status: 200, body: GeoHTTPBody("\(hash)  \(url.deletingPathExtension().lastPathComponent)"))
    }
    return GeoHTTPResponse(status: 200, body: GeoHTTPBody(bytes))
}

@Test(arguments: [false, true])
func automaticGeoUpdatePreservesLocalAndDisabledSlots(_ custom: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.dat")
    try Data("abc".utf8).write(to: file)
    let validator: GeoDataManager.Validator = { _, _ in }
    let manager = GeoDataManager(cacheDirectory: root, validator: validator)
    let source = GeoDataSource(provenance: "fixture", checksumProvenance: "fixture",
                               sha256: try manager.inventory(file: file, kind: .geoip).sha256)
    let old = GeoRelease(origin: .loyalsoldier, source: source, license: "fixture", version: "v1")
    let local = GeoRelease(origin: .custom, source: source, license: "fixture", version: "local")
    let store = GeoPairStore(manager: manager, approvedDownloads: [.geoip: [old]]) { _ in }
    let before = try await store.update(geoip: .download(old, GeoHTTPBody("abc")),
                                        geosite: custom ? .local(local, file) : .disable)
    let never = GeoAutomaticUpdate(read: { try await store.read() }, provider: GeoReleaseProvider { _, _ in
        Issue.record("Provider contacted before the due time")
        throw GeoDataError.invalidSource
    }, store: { _ in store })
    let checked = try #require(before.manifest.geoip?.verifiedAt)
    if case .notDue = try await never.check(at: checked.addingTimeInterval(86_399)) {} else {
        Issue.record("Pair became due early")
    }
    let updater = GeoAutomaticUpdate(read: { try await store.read() }, provider: GeoReleaseProvider { url, _ in
        #expect(url.lastPathComponent != "geosite.dat")
        return try autoGeoResponse(url)
    }, store: { GeoDatabaseServices.providerStore(cache: root, pair: $0, validate: validator) })
    let result = try await updater.check(at: checked.addingTimeInterval(86_400))
    guard case .published(let manifest) = result else {
        Issue.record("Expected an automatic update")
        return
    }
    #expect(manifest.geoip?.release.version == "v2")
    #expect(manifest.geosite == before.manifest.geosite)
    #expect(try await store.read() == manifest)
}

@Test(arguments: [false, true])
func automaticGeoUpdateDoesNotPublishAfterRaceOrCancellation(_ cancel: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("fixture.dat")
    try Data("abc".utf8).write(to: file)
    let validator: GeoDataManager.Validator = { _, _ in }
    let manager = GeoDataManager(cacheDirectory: root, validator: validator)
    let source = GeoDataSource(provenance: "fixture", checksumProvenance: "fixture",
                               sha256: try manager.inventory(file: file, kind: .geoip).sha256)
    let old = GeoRelease(origin: .loyalsoldier, source: source, license: "fixture", version: "v1")
    let store = GeoPairStore(manager: manager, approvedDownloads: [.geoip: [old]]) { _ in }
    let before = try await store.update(geoip: .download(old, GeoHTTPBody("abc")), geosite: .disable)
    let updater = GeoAutomaticUpdate(read: { try await store.read() }, provider: GeoReleaseProvider { url, _ in
        if url.lastPathComponent == "geoip.dat" {
            if cancel { throw CancellationError() }
            _ = try await store.update(geoip: .disable, geosite: .disable)
        }
        return try autoGeoResponse(url)
    }, store: { GeoDatabaseServices.providerStore(cache: root, pair: $0, validate: validator) })
    let due = try #require(before.manifest.geoip?.verifiedAt).addingTimeInterval(86_400)
    if cancel {
        await #expect(throws: CancellationError.self) { try await updater.check(at: due) }
        #expect(try await store.read() == before.manifest)
    } else {
        await #expect(throws: GeoUpdateError.superseded) { try await updater.check(at: due) }
        #expect(try await store.read()?.geoip == nil)
    }
}

@Test(arguments: ["v2", "v3"])
func providerUpdateRepairsOlderSlotWithoutReplacingEqualOrNewerSlot(_ siteVersion: String) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = GeoDataSource(provenance: "fixture", checksumProvenance: "fixture",
                               sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let ip = GeoRelease(origin: .loyalsoldier, source: source, license: "fixture", version: "v1")
    let site = GeoRelease(origin: .loyalsoldier, source: source, license: "fixture", version: siteVersion)
    let validate: GeoDataManager.Validator = { _, _ in }
    let store = GeoPairStore(manager: GeoDataManager(cacheDirectory: root, validator: validate),
                             approvedDownloads: [.geoip: [ip], .geosite: [site]]) { _ in }
    let before = try await store.update(geoip: .download(ip, GeoHTTPBody("abc")),
                                        geosite: .download(site, GeoHTTPBody("abc")))
    let updater = GeoAutomaticUpdate(read: { try await store.read() }, provider: GeoReleaseProvider { url, _ in
        #expect(url.lastPathComponent != "geosite.dat")
        return try autoGeoResponse(url)
    }, store: { GeoDatabaseServices.providerStore(cache: root, pair: $0, validate: validate) })
    let checked = try #require(before.manifest.geoip?.verifiedAt)
    guard case .published(let manifest) = try await updater.check(at: checked.addingTimeInterval(86_400)) else {
        Issue.record("The older GeoIP slot was not updated")
        return
    }
    #expect(manifest.geoip?.release.version == "v2")
    #expect(manifest.geosite == before.manifest.geosite)
}

@Test(.timeLimit(.minutes(1)))
func providerCancellationDuringPairValidationReleasesSharedGateWithoutPublishing() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = GeoDataSource(provenance: "fixture", checksumProvenance: "fixture",
                               sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let old = GeoRelease(origin: .loyalsoldier, source: source, license: "fixture", version: "v1")
    let manager = GeoDataManager(cacheDirectory: root) { _, _ in }
    let reader = GeoPairStore(manager: manager, approvedDownloads: [.geoip: [old], .geosite: [old]]) { _ in }
    let before = try await reader.update(geoip: .download(old, GeoHTTPBody("abc")),
                                         geosite: .download(old, GeoHTTPBody("abc")))
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (paused, release) = AsyncStream<Void>.makeStream()
    defer { release.finish() }
    let gate = GeoProviderUpdateGate()
    let updater = GeoAutomaticUpdate(read: { try await reader.read() },
                                     provider: GeoReleaseProvider { url, _ in try autoGeoResponse(url) },
                                     store: { pair in
        GeoPairStore(manager: manager, approvedDownloads: [.geoip: [pair.geoip], .geosite: [pair.geosite]]) { _ in
            signal.yield(())
            for await _ in paused {}
        }
    }, gate: gate)
    let checked = try #require(before.manifest.geoip?.verifiedAt)
    let update = Task {
        defer { signal.finish() }
        return try await updater.check(at: checked.addingTimeInterval(86_400))
    }
    defer { update.cancel() }
    var events = started.makeAsyncIterator()
    let began = await events.next()
    try #require(began != nil)
    #expect(try await reader.read() == before.manifest)
    await #expect(throws: GeoUpdateError.busy) { try await updater.updateNow() }
    update.cancel()
    await #expect(throws: CancellationError.self) { try await update.value }
    #expect(try await reader.read() == before.manifest)
    #expect(try await gate.run { true })
}
