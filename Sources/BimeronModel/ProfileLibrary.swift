import Foundation
import Darwin

public enum ProfileDeletionError: Error, Sendable {
    /// A nil UUID means no separate copy was confirmed. Reload before presenting the outcome.
    case conflict(savedCopy: UUID?)
}

public actor ProfileLibrary {
    public struct Snapshot: Sendable {
        public let profiles: [StoredProfile]
        public let unreadableCount: Int
    }

    private let directory: URL
    private var orderFile: URL { directory.appending(path: "order.json") }

    public init(directory: URL) { self.directory = directory }

    public static func defaultDirectory() -> URL {
        URL.applicationSupportDirectory.appending(path: "Bimeron/Profiles", directoryHint: .isDirectory)
    }

    public func load() throws -> Snapshot {
        try prepareDirectory()
        var profiles: [(profile: StoredProfile, created: Date)] = []
        var unreadableCount = 0
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension == "conf" }) {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { unreadableCount += 1; continue }
            do {
                let (bytes, info) = try ConfigDocument.readLimitedFile(url)
                let doc = try ConfigDocument(data: bytes)
                let snapshot = StoredProfile.FileSnapshot(bytes: bytes, info: info)
                profiles.append((StoredProfile(id: id, document: doc, fileSnapshot: snapshot), Self.creationDate(info)))
            } catch { unreadableCount += 1 }
        }
        let hasSavedOrder = FileManager.default.fileExists(atPath: orderFile.path)
        let order = (try? readOrder()) ?? []
        var positions: [UUID: Int] = [:]
        for (index, id) in order.enumerated() where positions[id] == nil { positions[id] = index }
        profiles.sort {
            if !hasSavedOrder {
                let names = $0.profile.document.name.localizedStandardCompare($1.profile.document.name)
                return names == .orderedSame
                    ? $0.profile.id.uuidString < $1.profile.id.uuidString
                    : names == .orderedAscending
            }
            let left = positions[$0.profile.id] ?? Int.max
            let right = positions[$1.profile.id] ?? Int.max
            if left != right { return left < right }
            return $0.created == $1.created
                ? $0.profile.id.uuidString < $1.profile.id.uuidString
                : $0.created < $1.created
        }
        return Snapshot(profiles: profiles.map(\.profile), unreadableCount: unreadableCount)
    }

    public func move(_ id: UUID, by offset: Int) throws -> [StoredProfile] {
        let visible = try load().profiles
        guard let index = visible.firstIndex(where: { $0.id == id }),
              visible.indices.contains(index + offset) else { return visible }
        var order = try completeOrder(including: visible)
        let other = visible[index + offset].id
        guard let from = order.firstIndex(of: id), let to = order.firstIndex(of: other) else { return visible }
        order.swapAt(from, to)
        try JSONEncoder().encode(order).write(to: orderFile, options: .atomic)
        return try load().profiles
    }

    // Keep saved slots for unreadable documents and pending deletion undo.
    private func completeOrder(including visible: [StoredProfile]) throws -> [UUID] {
        var order = try readOrder()
        var known = Set(order)
        for profile in visible {
            if known.insert(profile.id).inserted { order.append(profile.id) }
        }
        return order
    }

    private func readOrder() throws -> [UUID] {
        var info = stat()
        if lstat(orderFile.path, &info) != 0 && errno == ENOENT { return [] }
        let ids = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: orderFile))
        var seen: Set<UUID> = []
        return ids.filter { seen.insert($0).inserted }
    }

    public func add(_ document: ConfigDocument,
                    validate: @Sendable (URL) async throws -> Void = { _ in },
                    orderWarning: @Sendable (String) async -> Void = { _ in }) async throws -> StoredProfile {
        try await add(document, orderWarning: orderWarning, validate: validate)
    }

    /// Imports and editor creation share the same exclusive commit and order warning.
    public func add(_ document: ConfigDocument,
                    orderWarning: @Sendable (String) async -> Void,
                    validate: @Sendable (URL) async throws -> Void) async throws -> StoredProfile {
        try document.validateLocally()
        try prepareDirectory()
        let profile = StoredProfile(document: document)
        let (temporary, snapshot) = try stage(profile)
        defer { unlink(temporary.path) }
        try await validate(temporary)
        guard try ConfigDocument.readLimited(temporary) == Data(document.text.utf8) else {
            throw EditorSaveError.changedStaging
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try Task.checkCancellation()
        let destination = file(for: profile.id)
        // link is an atomic, exclusive commit: it cannot overwrite an existing profile.
        guard link(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        do {
            // Reload after validation: another actor call may have changed the visible order.
            let existing = try completeOrder(including: load().profiles).filter { $0 != profile.id }
            try JSONEncoder().encode(existing + [profile.id]).write(to: orderFile, options: .atomic)
        } catch {
            // The profile is already committed; a secondary order failure must not invite duplicate creation.
            await orderWarning("Profile added, but its list order could not be saved")
        }
        return StoredProfile(id: profile.id, document: profile.document, fileSnapshot: snapshot)
    }

    public func update(_ profile: StoredProfile) throws {
        try profile.document.validateLocally()
        guard FileManager.default.fileExists(atPath: file(for: profile.id).path) else { throw ProfileError.missing("Profile") }
        _ = try save(profile, replacing: true)
    }

    /// Editor-only save: validate the exact protected bytes that will be renamed.
    /// Cancellation observed before the atomic rename blocks the write; after this commit point it cannot undo the save.
    public func update(_ profile: StoredProfile, expectedOriginal: Data,
                       validate: @Sendable (URL) async throws -> Void) async throws {
        try profile.document.validateLocally()
        try prepareDirectory()
        let destination = file(for: profile.id)
        let (temporary, _) = try stage(profile)
        defer { unlink(temporary.path) }
        let creationDate = try destination.resourceValues(forKeys: [.creationDateKey]).creationDate
        try await validate(temporary)
        // Reject a validator that changed the staged document.
        guard try ConfigDocument.readLimited(temporary) == Data(profile.document.text.utf8) else {
            throw EditorSaveError.changedStaging
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if let creationDate {
            try FileManager.default.setAttributes([.creationDate: creationDate], ofItemAtPath: temporary.path)
        }
        guard try ConfigDocument.readLimited(destination) == expectedOriginal else {
            throw EditorSaveError.staleOriginal
        }
        try Task.checkCancellation()
        guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    public func saveWireGuard(_ wrapper: ConfigDocument, source: Data, fields: [String: String],
                              original: StoredProfile? = nil, expectedSource: Data? = nil,
                              orderWarning: @Sendable (String) async -> Void,
                              validate: @Sendable (URL) async throws -> Void) async throws -> StoredProfile {
        guard source.count <= ConfigDocument.sizeLimit else { throw ProfileError.tooLarge }
        try prepareDirectory()
        let id = UUID()
        let companion = directory.appending(path: id.uuidString + ".wg")
        let document = try WireGuardPair.materialize(wrapper, fields: fields, source: id)
        let staging = directory.appending(path: ".wg-" + id.uuidString)
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(staging.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: source)
        try handle.close()
        guard link(staging.path, companion.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        var committed = false
        defer { if !committed { unlink(companion.path) } }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: companion.path)
        let check: @Sendable (URL) async throws -> Void = { url in
            try await validate(url)
            guard try WireGuardPair.read(companion) == source else { throw EditorSaveError.changedStaging }
            if let original, let expectedSource,
               let previous = try WireGuardPair.companion(for: original.document, beside: url),
               try WireGuardPair.read(previous) != expectedSource {
                throw EditorSaveError.staleOriginal
            }
        }
        let saved: StoredProfile
        if let original {
            saved = StoredProfile(id: original.id, document: document)
            try await update(saved, expectedOriginal: Data(original.document.text.utf8), validate: check)
        } else {
            saved = try await add(document, orderWarning: orderWarning, validate: check)
        }
        committed = true
        return saved
    }

    public func importFile(_ original: URL,
                           orderWarning: @Sendable (String) async -> Void = { _ in }) async throws -> StoredProfile {
        let data = try ConfigDocument.readLimited(original)
        var document = try ConfigDocument(data: data)
        if document.name.isEmpty { document.set("Profile", "Name", original.deletingPathExtension().lastPathComponent) }
        try document.inlineFile(relativeTo: original)
        document.resolveFileReferences(relativeTo: original)
        return try await add(document, orderWarning: orderWarning)
    }

    @discardableResult public func delete(_ profile: StoredProfile) throws -> Date {
        guard let snapshot = profile.fileSnapshot else { throw ProfileDeletionError.conflict(savedCopy: nil) }
        return try delete(profile.id, expectedOriginal: snapshot.bytes, expectedFile: snapshot) { _ in }
    }

    @discardableResult public func delete(_ id: UUID, expectedOriginal: Data? = nil) throws -> Date {
        try delete(id, expectedOriginal: expectedOriginal) { _ in }
    }

    enum DeletionCheckpoint { case compared, moved, verified, restoring }

    func delete(_ id: UUID, expectedOriginal: Data?, expectedFile: StoredProfile.FileSnapshot? = nil,
                checkpoint: @Sendable (DeletionCheckpoint) throws -> Void) throws -> Date {
        try prepareDirectory()
        let url = file(for: id)
        var pathInfo = stat()
        guard lstat(url.path, &pathInfo) == 0, pathInfo.st_mode & S_IFMT == S_IFREG,
              expectedFile?.matches(pathInfo) != false else {
            throw ProfileDeletionError.conflict(savedCopy: nil)
        }
        let (bytes, original) = try ConfigDocument.readLimitedFile(url, noFollow: true)
        let actual = StoredProfile.FileSnapshot(bytes: bytes, info: original)
        guard actual.matches(pathInfo), expectedFile?.matches(original) != false,
              expectedOriginal.map({ $0 == bytes }) != false else {
            throw ProfileDeletionError.conflict(savedCopy: nil)
        }
        try checkpoint(.compared)

        // A crash or failed rollback leaves a discoverable profile, never a hidden temporary file.
        let copyID = UUID()
        let copy = file(for: copyID)
        guard renamex_np(url.path, copy.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var moved = stat()
        guard lstat(copy.path, &moved) == 0, moved.st_mode & S_IFMT == S_IFREG else {
            throw ProfileDeletionError.conflict(savedCopy: nil)
        }
        func stillMovedFile() -> Bool {
            var current = stat()
            return lstat(copy.path, &current) == 0 && current.st_dev == moved.st_dev
                && current.st_ino == moved.st_ino
        }
        do {
            try checkpoint(.moved)
            guard actual.matches(moved), stillMovedFile() else {
                throw ProfileDeletionError.conflict(savedCopy: nil)
            }
            let verified = try ConfigDocument.readLimitedFile(copy, noFollow: true)
            guard actual.matches(verified.info), verified.bytes == bytes else {
                throw ProfileDeletionError.conflict(savedCopy: nil)
            }
            try checkpoint(.verified)
            var replacement = stat()
            // Darwin unlink takes a path, so this last identity check narrows but cannot close the race.
            guard lstat(url.path, &replacement) != 0, errno == ENOENT, stillMovedFile() else {
                throw ProfileDeletionError.conflict(savedCopy: nil)
            }
            guard unlink(copy.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            guard stillMovedFile() else { throw ProfileDeletionError.conflict(savedCopy: nil) }
            try checkpoint(.restoring)
            guard renamex_np(copy.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                throw ProfileDeletionError.conflict(savedCopy: stillMovedFile() ? copyID : nil)
            }
            throw error
        }
        return Self.creationDate(original)
    }

    @discardableResult public func restore(_ profile: StoredProfile, created: Date? = nil) throws -> StoredProfile {
        try save(profile, replacing: false, created: created)
    }

    private static func creationDate(_ info: stat) -> Date {
        let birth = info.st_birthtimespec
        return Date(timeIntervalSince1970: TimeInterval(birth.tv_sec) + TimeInterval(birth.tv_nsec) / 1_000_000_000)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    public func file(for id: UUID) -> URL { directory.appending(path: id.uuidString + ".conf") }

    private func save(_ profile: StoredProfile, replacing: Bool, created: Date? = nil) throws -> StoredProfile {
        try prepareDirectory()
        let destination = file(for: profile.id)
        let creationDate = created ?? (replacing ? try? FileManager.default.attributesOfItem(atPath: destination.path)[.creationDate] as? Date : nil)
        let (temporary, snapshot) = try stage(profile)
        defer { unlink(temporary.path) }
        if let creationDate {
            try FileManager.default.setAttributes([.creationDate: creationDate], ofItemAtPath: temporary.path)
        }
        if replacing {
            guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else if link(temporary.path, destination.path) != 0 {
            if errno == EEXIST { throw ProfileError.duplicate("Profile") }
            throw CocoaError(.fileWriteUnknown)
        }
        return StoredProfile(id: profile.id, document: profile.document, fileSnapshot: snapshot)
    }

    private func stage(_ profile: StoredProfile) throws -> (URL, StoredProfile.FileSnapshot) {
        let temporary = directory.appending(path: UUID().uuidString + ".tmp")
        let data = Data(profile.document.text.utf8)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw CocoaError(.fileWriteUnknown) }
            try handle.close()
            return (temporary, .init(bytes: data, info: info))
        } catch {
            try? handle.close()
            unlink(temporary.path)
            throw error
        }
    }
}
