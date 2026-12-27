import Foundation

// Use one actor per private directory. The caller owns library ordering.
public actor LocalXrayStore {
    public struct Snapshot: Sendable {
        public let id: UUID
        public let name: String
        public let source: LocalXraySource
        public let file: URL?
        public let subscription: SubscriptionMetadata?
        fileprivate let revision: UUID
    }

    private struct Record: Codable {
        let name: String
        let origin: LocalXraySource.Origin
        let bytes: Data
        let selection: LocalXraySource.Selection?
        let file: URL?
        let subscription: SubscriptionMetadata?
        let revision: UUID
    }

    private let directory: URL

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let permissions = attributes[.posixPermissions] as? Int, permissions & 0o077 == 0
        else { throw LocalXraySource.Failure.invalidFile }
        self.directory = directory
    }

    private func path(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString + ".xray")
    }

    private func read(_ id: UUID) throws -> Record {
        let data = try LocalXraySource.readRegularFile(path(id), limit: LocalXraySource.byteLimit + 65536)
        return try PropertyListDecoder().decode(Record.self, from: data)
    }

    public struct Row: Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let isSubscription: Bool
    }

    public func rows() throws -> [Row] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xray" }
            .compactMap { url -> Row? in
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
                let record = try? read(id)
                return Row(id: id, name: record?.name ?? id.uuidString, isSubscription: record?.subscription != nil)
            }
            .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    public func load(_ id: UUID, inspect: @Sendable (Data) throws -> LocalXraySource.Inspection) throws -> Snapshot {
        let record = try read(id)
        let source = try LocalXraySource(origin: record.origin, bytes: record.bytes,
                                         restoring: record.selection, keepingUnavailableGroup: true, inspect: inspect)
        guard (record.subscription != nil) == (source.origin == .https) else {
            throw LocalXraySource.Failure.wrongOrigin
        }
        if let subscription = record.subscription { _ = try SubscriptionRoute(subscription.url) }
        guard (record.file != nil) == (source.origin == .file && source.isGroup)
        else { throw LocalXraySource.Failure.changedShape }
        return Snapshot(id: id, name: record.name, source: source, file: record.file, subscription: record.subscription, revision: record.revision)
    }

    public func save(name: String, source: LocalXraySource, file: URL? = nil,
                     subscription: SubscriptionMetadata? = nil, replacing old: Snapshot? = nil) throws -> Snapshot {
        let metadata = subscription ?? old?.subscription
        guard (metadata != nil) == (source.origin == .https) else { throw LocalXraySource.Failure.wrongOrigin }
        if let metadata { _ = try SubscriptionRoute(metadata.url) }
        let id = old?.id ?? UUID()
        let backing = source.origin == .file && source.isGroup ? file ?? old?.file : nil
        if let old {
            guard try read(id).revision == old.revision else { throw LocalXraySource.Failure.stale }
            guard source.origin == old.source.origin, backing == old.file,
                  source.origin != .file || old.source.isGroup || source.bytes == old.source.bytes
            else { throw LocalXraySource.Failure.wrongOrigin }
        }
        if source.origin == .file && source.isGroup {
            guard let backing, try LocalXraySource.readFile(backing) == source.bytes
            else { throw LocalXraySource.Failure.stale }
        }
        let record = Record(name: name, origin: source.origin, bytes: source.bytes,
                            selection: source.selection, file: backing, subscription: metadata, revision: UUID())
        let data = try PropertyListEncoder().encode(record)
        guard data.count <= LocalXraySource.byteLimit + 65536 else { throw LocalXraySource.Failure.tooLarge }
        try Task.checkCancellation()
        try data.write(to: path(id), options: .atomic)
        return Snapshot(id: id, name: name, source: source, file: backing, subscription: metadata, revision: record.revision)
    }

    // The handoff is synchronous so no other store operation can change the choice after the final check.
    public func handOffVerifiedSelection<Result: Sendable>(
        in snapshot: Snapshot,
        validate: @Sendable (Data) async throws -> Void,
        handOff: @Sendable (Data) throws -> Result
    ) async throws -> Result {
        guard let selection = snapshot.source.selection else { throw LocalXraySource.Failure.unavailable }
        try checkHandoffSnapshot(snapshot, selection: selection)
        let envelope = try LocalXrayCatalog.selectedEnvelope(
            for: snapshot.source, selection: selection, currentBytes: snapshot.source.bytes
        )
        try await validate(envelope)
        try Task.checkCancellation()
        try checkHandoffSnapshot(snapshot, selection: selection)
        return try handOff(envelope)
    }

    private func checkHandoffSnapshot(_ snapshot: Snapshot, selection: LocalXraySource.Selection) throws {
        let saved = try read(snapshot.id)
        guard saved.revision == snapshot.revision, saved.selection == selection,
              saved.bytes == snapshot.source.bytes, saved.file == snapshot.file
        else { throw LocalXraySource.Failure.stale }
        if let file = saved.file {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            guard try LocalXraySource.readFile(file) == saved.bytes else { throw LocalXraySource.Failure.stale }
        }
    }

    public func isCurrent(_ snapshot: Snapshot) throws -> Bool {
        try read(snapshot.id).revision == snapshot.revision
    }

    public func select(_ index: Int, in snapshot: Snapshot) throws -> Snapshot {
        var candidate = snapshot.source
        try candidate.select(index) { _ in }
        return try save(name: snapshot.name, source: candidate, replacing: snapshot)
    }
}

extension LocalXrayStore {
    public func refresh(_ bytes: Data, name: String, metadata: SubscriptionMetadata,
                        replacing old: Snapshot? = nil, at now: Date) throws -> Snapshot {
        var source = try LocalXraySource(origin: .https, bytes: bytes, inspect: LocalXrayCatalog.inspect)
        guard source.entries.contains(where: { $0.rejectionCode == nil }) else {
            throw SubscriptionRefresh.Failure.unavailable
        }
        if let old, let choice = old.source.selection {
            let previous = try LocalXrayCatalog.objects(old.source.bytes)
            let current = try LocalXrayCatalog.objects(bytes)
            guard previous.indices.contains(choice.index), current.count == source.entries.count else {
                throw LocalXraySource.Failure.stale
            }
            let keys = try current.indices.map { index in
                source.entries[index].rejectionCode == nil ? try SubscriptionRefresh.entryKey(current[index]) : nil
            }
            let update = try SubscriptionRefresh(expected: .init(id: old.id, revision: old.revision),
                                                 bytes: bytes, previousKey: SubscriptionRefresh.entryKey(previous[choice.index]),
                                                 inspectedKeys: keys)
            if let index = update.selectedIndex { try source.select(index) { _ in } }
        } else if old == nil, !source.isGroup {
            try source.select(0) { _ in }
        }
        var updated = old?.subscription ?? metadata
        updated.schedule.succeeded(at: now)
        return try save(name: name, source: source, subscription: updated, replacing: old)
    }

    public func changeSubscriptionURL(to url: URL, in snapshot: Snapshot, at now: Date) throws -> Snapshot {
        guard let old = snapshot.subscription else { throw LocalXraySource.Failure.wrongOrigin }
        var metadata = try SubscriptionMetadata(url: url, schedule: old.schedule)
        metadata.schedule.failed(.manualReview, at: now)
        return try save(name: snapshot.name, source: snapshot.source, subscription: metadata, replacing: snapshot)
    }

    public func changeInterval(_ interval: SubscriptionSchedule.Interval, in snapshot: Snapshot,
                               at now: Date) throws -> Snapshot {
        guard var metadata = snapshot.subscription else { throw LocalXraySource.Failure.wrongOrigin }
        metadata.schedule.change(to: interval, at: now)
        return try save(name: snapshot.name, source: snapshot.source, subscription: metadata, replacing: snapshot)
    }

    public func recordFailure(_ failure: SubscriptionFailure, in snapshot: Snapshot,
                              at now: Date) throws -> Snapshot {
        guard var metadata = snapshot.subscription else { throw LocalXraySource.Failure.wrongOrigin }
        metadata.schedule.failed(failure, at: now)
        return try save(name: snapshot.name, source: snapshot.source, subscription: metadata, replacing: snapshot)
    }

    public func clone(_ snapshot: Snapshot, name: String) throws -> Snapshot {
        let local = try LocalXraySource(origin: .text, bytes: snapshot.source.bytes,
                                        restoring: snapshot.source.selection, inspect: LocalXrayCatalog.inspect)
        return try save(name: name, source: local)
    }

    public func checkCurrent(_ snapshot: Snapshot) throws {
        guard try read(snapshot.id).revision == snapshot.revision else { throw LocalXraySource.Failure.stale }
    }

    public func remove(_ snapshot: Snapshot) throws {
        try checkCurrent(snapshot)
        try FileManager.default.removeItem(at: path(snapshot.id))
    }
}

extension LocalXrayStore {
    public func dueSubscriptions(at now: Date) throws -> [Snapshot] {
        try rows().filter(\.isSubscription).compactMap { row in
            guard let record = try? read(row.id),
                  record.subscription?.schedule.isDue(at: now) == true else { return nil }
            return try? load(row.id, inspect: LocalXrayCatalog.inspect)
        }
    }
}
