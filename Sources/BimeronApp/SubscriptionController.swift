import AppKit
import BimeronModel
import Foundation
import Observation

@MainActor @Observable final class SubscriptionController {
    typealias Download = @MainActor (URL, URL, SubscriptionDownload.Approval?, @escaping SubscriptionDownload.Progress) async throws -> Data
    private let download: Download
    private(set) var revision = UUID()
    private(set) var successfulRefreshes: [UUID: UUID] = [:]
    private(set) var menuRows: [LocalXrayStore.Row] = []
    private var removing: Set<UUID> = []
    private var active: [UUID: Task<LocalXrayStore.Snapshot, Error>] = [:]
    private var ticking = false
    private var timer: Timer?
    private var scheduledRefresh: Task<Void, Never>?
    private var wakeObserver: (any NSObjectProtocol)?

    init(download: @escaping Download = { url, confirmed, approval, progress in
        try await SubscriptionDownload.fetch(url, confirmedURL: confirmed, approve: approval, progress: progress)
    }) {
        self.download = download
    }

    struct ImportPreview: Identifiable {
        let id: UUID
        let entries: [LocalXraySource.Entry]

        var usableCount: Int { entries.filter { $0.rejectionCode == nil }.count }
    }

    private struct PendingImport {
        let id: UUID
        let name: String
        let metadata: SubscriptionMetadata
        let bytes: Data
    }

    private var importID: UUID?
    private var pendingImport: PendingImport?

    func prepareImport(id: UUID, name: String, url: URL, approve: SubscriptionDownload.Approval?,
                       progress: @escaping SubscriptionDownload.Progress) async throws -> ImportPreview {
        try Task.checkCancellation()
        importID = id
        pendingImport = nil
        let metadata = try SubscriptionMetadata(url: url)
        let bytes = try await download(url, url, approve, progress)
        try Task.checkCancellation()
        guard importID == id else { throw SubscriptionRefresh.Failure.stale }
        let source = try LocalXraySource(origin: .https, bytes: bytes, inspect: LocalXrayCatalog.inspect)
        let preview = ImportPreview(id: id, entries: source.entries)
        guard preview.usableCount > 0 else { throw SubscriptionRefresh.Failure.unavailable }
        pendingImport = PendingImport(id: id, name: name, metadata: metadata, bytes: bytes)
        return preview
    }

    func discardImport(id: UUID) {
        guard importID == id else { return }
        importID = nil
        pendingImport = nil
    }

    func confirmImport(id: UUID, in store: LocalXrayStore) async throws {
        try Task.checkCancellation()
        guard let pendingImport, importID == id, pendingImport.id == id else {
            throw SubscriptionRefresh.Failure.stale
        }
        discardImport(id: id)
        _ = try await store.refresh(pendingImport.bytes, name: pendingImport.name,
                                    metadata: pendingImport.metadata, at: Date())
        await catalogueChanged(in: store)
    }

    func refresh(_ snapshot: LocalXrayStore.Snapshot, store: LocalXrayStore, confirmedURL: URL? = nil,
                 approve: SubscriptionDownload.Approval? = nil,
                 validating: @escaping @MainActor () -> Void = {},
                 progress: @escaping SubscriptionDownload.Progress = { _, _ in }) async throws -> LocalXrayStore.Snapshot {
        try Task.checkCancellation()
        guard let metadata = snapshot.subscription, active[snapshot.id] == nil, !removing.contains(snapshot.id) else {
            throw SubscriptionFailure.denied
        }
        let url = metadata.url
        if let confirmedURL, !confirmedURL.absoluteString.utf8.elementsEqual(url.absoluteString.utf8) {
            throw SubscriptionFailure.denied
        }
        let task = Task {
            try Task.checkCancellation()
            try await store.checkCurrent(snapshot)
            try Task.checkCancellation()
            let bytes = try await download(url, url, approve, progress)
            try Task.checkCancellation()
            validating()
            try Task.checkCancellation()
            return try await store.refresh(bytes, name: snapshot.name, metadata: metadata, replacing: snapshot, at: Date())
        }
        active[snapshot.id] = task
        defer { active[snapshot.id] = nil }
        let updated = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        successfulRefreshes[snapshot.id] = UUID()
        revision = UUID()
        return updated
    }

    func start(store: LocalXrayStore) {
        guard timer == nil else { return }
        let tick: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.timer != nil else { return }
                self.enqueueDue(in: store, at: Date())
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in tick() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in tick() }
        tick()
    }
    func catalogueChanged(in store: LocalXrayStore) async {
        if let rows = try? await store.rows() { menuRows = rows.filter(\.isSubscription) }
        revision = UUID()
    }

    func remove(_ snapshot: LocalXrayStore.Snapshot, in store: LocalXrayStore) async throws {
        guard removing.insert(snapshot.id).inserted else { throw LocalXraySource.Failure.stale }
        defer { removing.remove(snapshot.id) }
        active[snapshot.id]?.cancel()
        try await store.remove(snapshot)
        successfulRefreshes[snapshot.id] = nil
        await catalogueChanged(in: store)
    }

    @discardableResult
    func enqueueDue(in store: LocalXrayStore, at now: Date) -> Task<Void, Never> {
        if let scheduledRefresh { return scheduledRefresh }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.scheduledRefresh = nil }
            await self.runDue(in: store, at: now)
        }
        scheduledRefresh = task
        return task
    }

    func runDue(in store: LocalXrayStore, at now: Date) async {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        if let rows = try? await store.rows() { menuRows = rows.filter(\.isSubscription) }
        let due = (try? await store.dueSubscriptions(at: now)) ?? []
        for snapshot in due {
            guard !Task.isCancelled, active[snapshot.id] == nil else { continue }
            do { _ = try await refresh(snapshot, store: store) }
            catch {
                guard !Task.isCancelled, let failure = Self.retryFailure(for: error),
                      failure != .cancelled else { continue }
                if (try? await store.recordFailure(failure, in: snapshot, at: Date())) != nil {
                    revision = UUID()
                }
            }
        }
    }

    private static func retryFailure(for error: Error) -> SubscriptionFailure? {
        if let failure = error as? SubscriptionFailure { return failure }
        if let failure = error as? LocalXraySource.Failure {
            switch failure {
            case .syntax, .invalidUTF8, .emptyGroup, .tooLarge: return .invalidResponse
            default: return nil
            }
        }
        if case SubscriptionRefresh.Failure.unavailable = error { return .invalidResponse }
        if error is CancellationError { return .cancelled }
        return nil
    }

    func stop() {
        scheduledRefresh?.cancel()
        for task in active.values { task.cancel() }
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }

}

extension SubscriptionController {
    static func message(for error: Error) -> String {
        switch error as? SubscriptionFailure {
        case .timeout: "Subscription download timed out."
        case .tls: "Subscription TLS verification failed."
        case .tooLarge: "Subscription exceeds 4 MiB."
        case .invalidURL: "Enter an HTTPS subscription URL without credentials or a fragment."
        case .denied, .manualReview: "Subscription redirect requires approval."
        default: "Could not update the subscription."
        }
    }
}
