import BimeronGeoData
import Foundation

/// A one-hop HTTPS transport. Redirect policy belongs to GeoReleaseProvider.
struct GeoURLSessionHTTP: Sendable {
    private let session: URLSession
    private let beforeRead: (@Sendable (Int) async -> Void)?

    init(configuration: URLSessionConfiguration = .ephemeral,
         beforeRead: (@Sendable (Int) async -> Void)? = nil) {
        self.beforeRead = beforeRead
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func response(url: URL, limit: Int) async throws -> GeoHTTPResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bimeron", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: NoGeoRedirect())
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw GeoDataError.invalidSource
        }
        let location = http.value(forHTTPHeaderField: "Location")
        if http.statusCode != 200 {
            bytes.task.cancel()
            return GeoHTTPResponse(status: http.statusCode, location: location, body: EmptyGeoBody())
        }
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw GeoDataError.invalidSize
        }
        return GeoHTTPResponse(status: http.statusCode, body: GeoURLSessionBody(bytes: bytes, limit: limit, beforeRead: beforeRead))
    }
}

final class NoGeoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct EmptyGeoBody: GeoDataTransport {
    func nextChunk(maxBytes: Int) async throws -> Data? { nil }
}

private actor GeoURLSessionBody: GeoDataTransport {
    private var iterator: URLSession.AsyncBytes.AsyncIterator
    private let task: URLSessionTask
    private let beforeRead: (@Sendable (Int) async -> Void)?
    private var remaining: Int
    private var reading = false
    private var ended = false

    init(bytes: URLSession.AsyncBytes, limit: Int, beforeRead: (@Sendable (Int) async -> Void)?) {
        self.beforeRead = beforeRead
        iterator = bytes.makeAsyncIterator()
        task = bytes.task
        remaining = limit
    }

    deinit { task.cancel() }

    func nextChunk(maxBytes: Int) async throws -> Data? {
        guard maxBytes > 0, !reading else { throw GeoDataError.invalidSize }
        guard !ended else { return nil }
        reading = true
        defer { reading = false }
        let capacity = min(maxBytes, GeoDataManager.chunkBytes, remaining + 1)
        var chunk = Data(capacity: capacity)
        // The iterator has one consumer. The reading guard also covers suspended reads.
        nonisolated(unsafe) var cursor = iterator
        do {
            try await withTaskCancellationHandler {
                await beforeRead?(remaining)
                while chunk.count < capacity {
                    try Task.checkCancellation()
                    guard let byte = try await cursor.next() else {
                        ended = true
                        break
                    }
                    guard chunk.count < remaining else { throw GeoDataError.invalidSize }
                    chunk.append(byte)
                }
            } onCancel: { [task] in
                task.cancel()
            }
            iterator = cursor
            remaining -= chunk.count
            return chunk.isEmpty ? nil : chunk
        } catch {
            ended = true
            task.cancel()
            throw error
        }
    }
}
