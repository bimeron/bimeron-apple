import Foundation

/// A single HTTP hop. The injected client must not follow redirects or eagerly buffer the body.
public struct GeoHTTPResponse: Sendable {
    public let status: Int
    public let location: String?
    public let body: any GeoDataTransport

    public init(status: Int, location: String? = nil, body: any GeoDataTransport) {
        self.status = status
        self.location = location
        self.body = body
    }
}

public enum GeoReleaseProviderError: Error, Equatable {
    case notNewer, timedOut
}

public struct GeoReleaseProvider: Sendable {
    public typealias HTTP = @Sendable (URL, Int) async throws -> GeoHTTPResponse

    public struct Pair: Sendable {
        public let geoip: GeoRelease
        public let geosite: GeoRelease
        fileprivate let ipURL: URL
        fileprivate let siteURL: URL
        fileprivate let deadline: ContinuousClock.Instant
    }

    private let http: HTTP
    private static let repository = "Loyalsoldier/v2ray-rules-dat"
    private static let hosts: Set<String> = ["api.github.com", "github.com", "release-assets.githubusercontent.com"]

    public init(http: @escaping HTTP) { self.http = http }

    public func release(knownTag: String? = nil) async throws -> Pair {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct Metadata: Decodable {
            let tag_name: String
            let assets: [Asset]
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        let latest = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        let bytes = try await collect(latest, limit: 1_048_576, deadline: deadline)
        let metadata = try JSONDecoder().decode(Metadata.self, from: bytes)
        let tag = metadata.tag_name
        guard !tag.isEmpty, tag.lowercased() != "latest", tag != ".", tag != "..",
              !tag.contains("/"), !tag.contains("\\"), !tag.contains("%"),
              !tag.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let encoded = tag.addingPercentEncoding(withAllowedCharacters: CharacterSet(
                charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
              )) else { throw GeoDataError.invalidSource }
        if let knownTag, tag.compare(knownTag, options: [.numeric, .literal]) != .orderedDescending {
            throw GeoReleaseProviderError.notNewer
        }
        let base = "https://github.com/\(Self.repository)/releases/download/\(encoded)/"
        let ipURL = URL(string: base + "geoip.dat")!
        let siteURL = URL(string: base + "geosite.dat")!
        for file in [ipURL, siteURL] {
            for suffix in ["", ".sha256sum"] {
                let name = file.lastPathComponent + suffix
                let expected = file.absoluteString + suffix
                let matches = metadata.assets.filter { $0.name == name || $0.browser_download_url == expected }
                guard matches.count == 1, matches[0].name == name,
                      matches[0].browser_download_url == expected else { throw GeoDataError.invalidSource }
            }
        }
        let ip = try await release(tag: tag, kind: .geoip, url: ipURL, deadline: deadline)
        let site = try await release(tag: tag, kind: .geosite, url: siteURL, deadline: deadline)
        return Pair(geoip: ip, geosite: site, ipURL: ipURL, siteURL: siteURL, deadline: deadline)
    }

    public func downloads(for pair: Pair, kinds: Set<GeoDataKind> = Set(GeoDataKind.allCases))
        async throws -> (geoip: GeoChange, geosite: GeoChange) {
        func change(_ kind: GeoDataKind, _ url: URL, _ release: GeoRelease) async throws -> GeoChange {
            guard kinds.contains(kind) else { return .keep }
            let reply = try await response(url, limit: GeoDataManager.maximumBytes, deadline: pair.deadline)
            return .download(release, TimedGeoBody(body: reply.body, deadline: pair.deadline))
        }
        let ip = try await change(.geoip, pair.ipURL, pair.geoip)
        let site = try await change(.geosite, pair.siteURL, pair.geosite)
        return (ip, site)
    }

    private func release(tag: String, kind: GeoDataKind, url: URL, deadline: ContinuousClock.Instant) async throws -> GeoRelease {
        let checksumURL = URL(string: url.absoluteString + ".sha256sum")!
        let data = try await collect(checksumURL, limit: 4096, deadline: deadline)
        var bytes = Array(data)
        if bytes.last == 10 {
            bytes.removeLast()
            if bytes.last == 13 { bytes.removeLast() }
        }
        let name = Array((kind.rawValue + ".dat").utf8)
        guard bytes.count == 66 + name.count, bytes[64] == 32,
              bytes[65] == 32 || bytes[65] == 42, Array(bytes.dropFirst(66)) == name,
              bytes.prefix(64).allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else { throw GeoDataError.invalidSource }
        let sha256 = String(decoding: bytes.prefix(64), as: UTF8.self).lowercased()
        return GeoRelease(origin: .loyalsoldier,
                          source: GeoDataSource(provenance: url.absoluteString,
                                                checksumProvenance: checksumURL.absoluteString, sha256: sha256),
                          license: "GPL-3.0", version: tag)
    }

    private func collect(_ url: URL, limit: Int, deadline: ContinuousClock.Instant) async throws -> Data {
        let reply = try await response(url, limit: limit, deadline: deadline)
        let body = TimedGeoBody(body: reply.body, deadline: deadline)
        var data = Data()
        while let chunk = try await body.nextChunk(maxBytes: min(GeoDataManager.chunkBytes, limit + 1 - data.count)) {
            try Task.checkCancellation()
            guard !chunk.isEmpty, chunk.count <= limit - data.count else { throw GeoDataError.invalidSize }
            data.append(chunk)
        }
        return data
    }

    private func response(_ initial: URL, limit: Int, deadline: ContinuousClock.Instant) async throws -> GeoHTTPResponse {
        var url = initial
        for hop in 0...5 {
            try Task.checkCancellation()
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  components.scheme?.lowercased() == "https",
                  components.port == nil || components.port == 443,
                  let host = components.host?.lowercased(), Self.hosts.contains(host),
                  components.user == nil, components.password == nil, components.fragment == nil
            else { throw GeoDataError.invalidSource }
            let request = url
            let response = try await geoHTTPDeadline(deadline) { try await http(request, limit) }
            if response.status == 200 { return response }
            guard [301, 302, 303, 307, 308].contains(response.status), hop < 5,
                  let location = response.location, !location.isEmpty,
                  let redirected = URL(string: location, relativeTo: url)?.absoluteURL
            else { throw GeoDataError.invalidSource }
            url = redirected
        }
        throw GeoDataError.invalidSource
    }
}

private struct TimedGeoBody: GeoDataTransport {
    let body: any GeoDataTransport
    let deadline: ContinuousClock.Instant

    func nextChunk(maxBytes: Int) async throws -> Data? {
        try await geoHTTPDeadline(deadline) { try await body.nextChunk(maxBytes: maxBytes) }
    }
}

/// HTTP implementations and body readers cooperate with task cancellation.
private func geoHTTPDeadline<Value: Sendable>(
    _ deadline: ContinuousClock.Instant, operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let clock = ContinuousClock()
    let stop = min(deadline, clock.now.advanced(by: .seconds(30)))
    guard clock.now < stop else { throw GeoReleaseProviderError.timedOut }
    return try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await clock.sleep(until: stop)
            throw GeoReleaseProviderError.timedOut
        }
        defer { group.cancelAll() }
        guard let value = try await group.next(), clock.now < stop else {
            throw GeoReleaseProviderError.timedOut
        }
        return value
    }
}
