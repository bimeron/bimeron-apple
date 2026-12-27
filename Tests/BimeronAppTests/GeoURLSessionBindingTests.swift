import Foundation
import BimeronGeoData
import Testing
@testable import BimeronApp

private final class GeoBindingURLProtocol: URLProtocol, @unchecked Sendable {
    static let stops = AsyncStream<URL>.makeStream()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let status: Int
        let headers: [String: String]
        switch url.path {
        case "/initial":
            #expect(task?.delegate is NoGeoRedirect)
            status = 302
            headers = ["Location": "https://release-assets.githubusercontent.com/next"]
        case "/next":
            #expect(task?.delegate is NoGeoRedirect)
            status = 200
            headers = [:]
        case "/pause":
            status = 200
            headers = [:]
        default:
            Issue.record("Unexpected synthetic request")
            client.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if url.path == "/pause" {
            client.urlProtocol(self, didLoad: Data(repeating: 0xA5, count: GeoDataManager.chunkBytes))
        } else if status == 200 {
            client.urlProtocol(self, didLoad: Data("abc".utf8))
        }
        // Keep the response open after the first block so the consumer can cancel.
        if url.path != "/pause" { client.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {
        guard let url = request.url, url.path == "/pause" else { return }
        Self.stops.continuation.yield(url)
    }
}

private func geoBindingHTTP(beforeRead: (@Sendable (Int) async -> Void)? = nil) -> GeoURLSessionHTTP {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [GeoBindingURLProtocol.self]
    return GeoURLSessionHTTP(configuration: configuration, beforeRead: beforeRead)
}

@Test(.timeLimit(.minutes(1)))
func geoURLSessionBindsRedirectDelegateToEachActualTask() async throws {
    let http = geoBindingHTTP()
    let initial = try #require(URL(string: "https://github.com/initial"))
    let redirect = try await http.response(url: initial, limit: 3)
    #expect(redirect.status == 302)
    let location = try #require(redirect.location)
    let next = try #require(URL(string: location))
    let final = try await http.response(url: next, limit: 3)
    #expect(final.status == 200)
    #expect(try await final.body.nextChunk(maxBytes: 3) == Data("abc".utf8))
    #expect(try await final.body.nextChunk(maxBytes: 3) == nil)
}

private enum GeoTestWaitError: Error {
    case timedOut(String)
    case signalEnded(String)
}

private func geoTestWait<Value: Sendable>(
    _ label: String, operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let (results, result) = AsyncStream<Result<Value, Error>>.makeStream()
    let worker = Task {
        do { result.yield(.success(try await operation())) }
        catch { result.yield(.failure(error)) }
    }
    let timer = Task {
        do {
            try await Task.sleep(for: .seconds(10))
            result.yield(.failure(GeoTestWaitError.timedOut(label)))
        } catch {}
    }
    defer {
        worker.cancel()
        timer.cancel()
        result.finish()
    }
    var iterator = results.makeAsyncIterator()
    guard let completed = await iterator.next() else { throw GeoTestWaitError.signalEnded(label) }
    return try completed.get()
}

private actor GeoTestReadPause {
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait(started: AsyncStream<Void>.Continuation) async {
        guard !released else { return }
        await withCheckedContinuation { pending in
            continuation = pending
            started.yield(())
            started.finish()
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@Test(.timeLimit(.minutes(1)))
func geoURLSessionCanCancelAfterReceivingFirstBlock() async throws {
    let blockSize = GeoDataManager.chunkBytes
    let (reading, signal) = AsyncStream<Void>.makeStream()
    let pause = GeoTestReadPause()
    let http = geoBindingHTTP { remaining in
        guard remaining == blockSize else { return }
        await pause.wait(started: signal)
    }
    let url = try #require(URL(string: "https://github.com/pause?id=\(UUID().uuidString)"))
    let response = try await geoTestWait("response headers") {
        try await http.response(url: url, limit: 2 * blockSize)
    }
    let first = try await geoTestWait("first body block") {
        try await response.body.nextChunk(maxBytes: blockSize)
    }
    try #require(first == Data(repeating: 0xA5, count: blockSize))

    let operation = Task {
        defer { signal.finish() }
        do {
            _ = try await response.body.nextChunk(maxBytes: blockSize)
            Issue.record("An unfinished response returned without cancellation")
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            Issue.record("Unexpected cancellation result: \(error)")
        }
    }

    do {
        try await geoTestWait("second read started") {
            var events = reading.makeAsyncIterator()
            guard await events.next() != nil else { throw GeoTestWaitError.signalEnded("second read started") }
        }
        #expect(GeoDatabasesView.Action.cancel.cancelOperation(operation))
        try await geoTestWait("URLProtocol.stopLoading") {
            for await event in GeoBindingURLProtocol.stops.stream {
                if event == url { return }
            }
            throw GeoTestWaitError.signalEnded("URLProtocol.stopLoading")
        }
        await pause.release()
        try await geoTestWait("cancelled block completed") { await operation.value }
    } catch {
        operation.cancel()
        await pause.release()
        throw error
    }
}
