import Foundation

public enum SubscriptionFailure: Error, Equatable {
    case invalidURL, tooManyRedirects, manualReview, denied, tooLarge
    case timeout, tls, cancelled, network, invalidResponse
}

struct SubscriptionRoute {
    private(set) var origin: String
    private var hops = 0

    init(_ url: URL) throws {
        guard url.baseURL == nil, url.scheme?.lowercased() == "https",
              let host = url.host(percentEncoded: true), !host.isEmpty, !host.contains("%"),
              url.user() == nil, url.password() == nil, url.fragment() == nil,
              (1...65535).contains(url.port ?? 443) else { throw SubscriptionFailure.invalidURL }
        let port = url.port ?? 443
        origin = "https://" + host.lowercased() + (port == 443 ? "" : ":\(port)")
    }

    mutating func follow(_ url: URL) throws -> (String, String)? {
        let next = try Self(url).origin
        guard hops < 5 else { throw SubscriptionFailure.tooManyRedirects }
        hops += 1
        defer { origin = next }
        return origin == next ? nil : (origin, next)
    }
}

// URLSession delivers every delegate callback on the main queue.
@MainActor
public final class SubscriptionDownload: NSObject, @preconcurrency URLSessionDataDelegate {
    public typealias Approval = @MainActor (String, String) async -> Bool
    public typealias Progress = @MainActor (Int, Int?) -> Void
    static let limit = 4 * 1024 * 1024
    private let url: URL
    private var route: SubscriptionRoute
    private let approve: Approval?
    private let progress: Progress
    private var session: URLSession?
    private var deadline: Task<Void, Never>?
    private var prompt: Task<Void, Never>?
    private var redirect: (@Sendable (URLRequest?) -> Void)?
    private var result: CheckedContinuation<Data, Error>?
    private var bytes = Data()
    private var total: Int?

    init(url: URL, confirmedURL: URL?, approve: Approval?, progress: @escaping Progress) throws {
        guard url.absoluteString.utf8.elementsEqual(confirmedURL?.absoluteString.utf8 ?? "".utf8) else {
            throw SubscriptionFailure.denied
        }
        self.url = url
        self.route = try SubscriptionRoute(url)
        self.approve = approve
        self.progress = progress
    }

    public nonisolated static func validate(_ url: URL) throws {
        _ = try SubscriptionRoute(url)
    }

    public static func fetch(_ url: URL, confirmedURL: URL?, approve: Approval? = nil,
                             progress: @escaping Progress = { _, _ in }) async throws -> Data {
        let download = try SubscriptionDownload(url: url, confirmedURL: confirmedURL, approve: approve, progress: progress)
        return try await download.run(configuration: .ephemeral, timeout: .seconds(20))
    }

    func run(configuration: URLSessionConfiguration, timeout: Duration) async throws -> Data {
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 20
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                result = continuation
                guard !Task.isCancelled else { return finish(.failure(.cancelled)) }
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
                self.session = session
                deadline = Task {
                    do { try await Task.sleep(for: timeout) } catch { return }
                    finish(.failure(.timeout))
                }
                session.dataTask(with: url).resume()
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(.cancelled)) }
        }
    }

    private func finish(_ outcome: Result<Data, SubscriptionFailure>) {
        guard let continuation = result else { return }
        result = nil
        deadline?.cancel()
        prompt?.cancel()
        redirect?(nil)
        redirect = nil
        session?.invalidateAndCancel()
        session = nil
        continuation.resume(with: outcome)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard result != nil, let url = request.url else {
            completionHandler(nil)
            return finish(.failure(.invalidURL))
        }
        redirect = completionHandler
        do {
            if let (from, to) = try route.follow(url) {
                guard let approve else { return finish(.failure(.manualReview)) }
                prompt = Task {
                    guard await approve(from, to) else { return finish(.failure(.denied)) }
                    allow(url)
                }
            } else {
                allow(url)
            }
        } catch {
            finish(.failure(error as? SubscriptionFailure ?? .invalidURL))
        }
    }

    private func allow(_ url: URL) {
        let callback = redirect
        redirect = nil
        callback?(URLRequest(url: url))
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                           didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard result != nil, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            completionHandler(.cancel)
            return finish(.failure(.invalidResponse))
        }
        guard response.expectedContentLength <= Self.limit else {
            completionHandler(.cancel)
            return finish(.failure(.tooLarge))
        }
        total = response.expectedContentLength > 0 ? Int(response.expectedContentLength) : nil
        progress(0, total)
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard result != nil else { return }
        guard data.count <= Self.limit - bytes.count else { return finish(.failure(.tooLarge)) }
        bytes.append(data)
        progress(bytes.count, total)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return finish(.success(bytes)) }
        switch (error as? URLError)?.code {
        case .timedOut: finish(.failure(.timeout))
        case .cancelled: finish(.failure(.cancelled))
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired: finish(.failure(.tls))
        default: finish(.failure(.network))
        }
    }
}
