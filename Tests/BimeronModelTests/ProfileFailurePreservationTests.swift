import Darwin
import Foundation
import Testing
@testable import BimeronModel

@Test func failedImportPreservesPopulatedLibraryAndSourceBytes() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let original = source.appending(path: "Rejected.conf")
    try Data("\u{FEFF}# Keep this source verbatim\r\n[Profile]\r\nVersion = 1\r\nName = Rejected\r\n[AccessKey]\r\nFile = absent.key\r\nXFuture = retained\r\n".utf8).write(to: original)
    let directory = root.appending(path: "library")
    let library = try await populatedPreservationLibrary(at: directory)
    let sourceBefore = try preservationFiles(in: source)
    let libraryBefore = try preservationFiles(in: directory)

    await #expect(throws: ProfileError.unreadableKey) { try await library.importFile(original) }

    #expect(try preservationFiles(in: source) == sourceBefore)
    #expect(try preservationFiles(in: directory) == libraryBefore)
}

@Test(arguments: ["reject", "tamper", "cancel"])
func failedCreationPreservesExactDraftAndPopulatedLibrary(_ mode: String) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let before = try preservationFiles(in: root)
    let draftBytes = Data("\u{FEFF}# Retain draft formatting\r\n[Profile]\r\nVersion = 1\r\nName = Retained draft\r\nXFuture = untouched\r\n\r\n[AccessKey]\r\nKey = ss://example\r\n# Keep this trailing comment\r\n".utf8)
    let document = try ConfigDocument(data: draftBytes)
    let (validating, signal) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
    let task = Task {
        defer { signal.finish() }
        return try await library.add(document) { url in
            if mode == "reject" { throw ProfileError.invalid("Core fixture") }
            if mode == "tamper" { try Data("tampered".utf8).write(to: url) }
            if mode == "cancel" {
                await withCheckedContinuation { continuation in
                    signal.yield(continuation)
                }
            }
        }
    }
    if mode == "cancel" {
        var validations = validating.makeAsyncIterator()
        let resume = try #require(await validations.next())
        task.cancel()
        resume.resume()
    }
    switch mode {
    case "reject":
        await #expect(throws: ProfileError.invalid("Core fixture")) { try await task.value }
    case "tamper":
        await #expect { try await task.value } throws: { error in
            if case EditorSaveError.changedStaging = error { return true }
            return false
        }
    default:
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    #expect(Data(document.text.utf8) == draftBytes)
    #expect(try preservationFiles(in: root) == before)
}

private func privatePreservationRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    return root
}

private func populatedPreservationLibrary(at directory: URL) async throws -> ProfileLibrary {
    let library = ProfileLibrary(directory: directory)
    _ = try await library.add(ConfigDocument.new(name: "First", key: "ss://first"))
    let second = try await library.add(ConfigDocument.new(name: "Second", key: "ss://second"))
    _ = try await library.move(second.id, by: -1)
    return library
}

private func preservationFiles(in directory: URL) throws -> [String: Data] {
    let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    return try Dictionary(uniqueKeysWithValues: entries.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
}

@Test(arguments: [false, true])
func addingPreservesUnavailableProfilePosition(deleted: Bool) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let before = try await library.load().profiles
    let first = try #require(before.first)
    let url = await library.file(for: first.id)
    let original = try Data(contentsOf: url)
    if deleted {
        try await library.delete(first.id)
    } else {
        try Data([0xff]).write(to: url)
    }
    let added = try await library.add(ConfigDocument.new(name: "Third", key: "ss://third"))
    if deleted {
        try await library.restore(first)
    } else {
        #expect(try Data(contentsOf: url) == Data([0xff]))
        try original.write(to: url)
    }
    let restarted = try await ProfileLibrary(directory: root).load()
    #expect(restarted.profiles.map(\.id) == before.map(\.id) + [added.id])
}

@Test(arguments: [false, true])
func missingOrChangedOriginalDuringValidationIsPreserved(missing: Bool) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let profile = try #require(profiles.first)
    let url = await library.file(for: profile.id)
    let original = try Data(contentsOf: url)
    var expected = try preservationFiles(in: root)
    let replacement = original + Data("# External edit\n".utf8)
    expected[url.lastPathComponent] = missing ? nil : replacement
    await #expect(throws: (any Error).self) {
        try await library.update(profile, expectedOriginal: original) { _ in
            if missing { try FileManager.default.removeItem(at: url) }
            else { try replacement.write(to: url) }
        }
    }
    #expect(try preservationFiles(in: root) == expected)
    let restarted = try await ProfileLibrary(directory: root).load()
    #expect(restarted.profiles.map(\.id) == profiles.dropFirst(missing ? 1 : 0).map(\.id))
}

@Test(arguments: ["invalid", "oversized", "expanded"])
func invalidExternalKeyLeavesSourceAndLibraryIntact(_ mode: String) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "library")
    let library = try await populatedPreservationLibrary(at: directory)
    let before = try preservationFiles(in: directory)
    let source = root.appending(path: "Example.conf")
    let key = root.appending(path: "example.key")
    let config = Data("[Profile]\nVersion = 1\nName = Example\n[AccessKey]\nFile = example.key\n".utf8)
    let limit = ConfigDocument.sizeLimit + (mode == "oversized" ? 1 : 0)
    let bytes = mode == "invalid" ? Data([0xff]) : Data(("ss://" + String(repeating: "é", count: (limit - 5) / 2)
        + (limit.isMultiple(of: 2) ? "x" : "")).utf8)
    try config.write(to: source)
    try bytes.write(to: key)
    let expected: ProfileError = mode == "invalid" ? .invalidUTF8 : .tooLarge
    await #expect(throws: expected) { try await library.importFile(source) }
    #expect(try Data(contentsOf: key) == bytes)
    #expect(try Data(contentsOf: source) == config)
    #expect(try preservationFiles(in: directory) == before)
}

@Test func undoCannotOverwriteAnExternallyRestoredProfile() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let created = try await library.delete(first.id)
    let url = await library.file(for: first.id)
    try Data((first.document.text + "# External edit\n").utf8).write(to: url)
    let before = try preservationFiles(in: root)
    await #expect(throws: ProfileError.duplicate("Profile")) {
        try await library.restore(first, created: created)
    }
    #expect(try preservationFiles(in: root) == before)
    let restarted = try await ProfileLibrary(directory: root).load()
    #expect(restarted.profiles.map(\.id) == profiles.map(\.id))
}

@Test func sameNameProfilesMoveAndDeleteByID() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = ProfileLibrary(directory: root)
    let first = try await library.add(ConfigDocument.new(name: "Same", key: "ss://first"))
    let second = try await library.add(ConfigDocument.new(name: "Same", key: "ss://second"))
    #expect(first.id != second.id)
    #expect(try await library.move(second.id, by: -1) == [second, first])
    let created = try await library.delete(first.id)
    let restarted = ProfileLibrary(directory: root)
    #expect(try await restarted.load().profiles == [second])
    try await restarted.restore(first, created: created)
    #expect(try await restarted.load().profiles == [second, first])
}

@Test func failedMovePreservesSavedOrderAcrossRestart() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let before = try preservationFiles(in: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let order = root.appending(path: "order.json")
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: order.path)
    defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: order.path) }

    await #expect(throws: CocoaError.self) { try await library.move(first.id, by: 1) }

    #expect(try preservationFiles(in: root) == before)
    #expect(try await ProfileLibrary(directory: root).load().profiles == profiles)
}

@Test func staleDeletePreservesExternalReplacement() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let url = await library.file(for: first.id)
    try Data((first.document.text + "# Changed\n").utf8).write(to: url, options: .atomic)
    let before = try preservationFiles(in: root)
    await #expect {
        try await library.delete(first.id, expectedOriginal: Data(first.document.text.utf8))
    } throws: { error in
        if case ProfileDeletionError.conflict(savedCopy: nil) = error { return true }
        return false
    }
    #expect(try preservationFiles(in: root) == before)
}

@Test func restoreLeavesDanglingSymlinkIntact() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let url = await library.file(for: first.id)
    try await library.delete(first.id, expectedOriginal: Data(first.document.text.utf8))
    try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: "missing")
    await #expect(throws: ProfileError.duplicate("Profile")) { try await library.restore(first) }
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == "missing")
}

@Test func creationRespectsMoveDuringValidation() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let added = try await library.add(ConfigDocument.new(name: "Third", key: "ss://third")) { _ in
        _ = try await library.move(first.id, by: 1)
    }
    #expect(try await ProfileLibrary(directory: root).load().profiles == Array(profiles.reversed()) + [added])
}

private actor ImportWarnings {
    var count = 0
    func record() { count += 1 }
}

@Test(arguments: ["malformed", "immutable", "dangling"])
func orderFailurePreservesCommittedImportAndOrder(_ mode: String) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "library")
    let library = try await populatedPreservationLibrary(at: directory)
    let order = directory.appending(path: "order.json")
    let saved = try Data(contentsOf: order)
    let source = root.appending(path: "external.conf")
    let bytes = Data(try ConfigDocument.new(name: "Imported", key: "ss://third").text.utf8)
    try bytes.write(to: source)
    if mode == "malformed" {
        try Data("[".utf8).write(to: order)
    } else if mode == "dangling" {
        try FileManager.default.removeItem(at: order)
        try FileManager.default.createSymbolicLink(atPath: order.path, withDestinationPath: "missing")
    } else {
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: order.path)
    }
    defer {
        if mode == "immutable" { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: order.path) }
    }
    let before = try await library.load().profiles
    let first = try #require(before.first)
    await #expect(throws: (any Error).self) { try await library.move(first.id, by: 1) }
    let warnings = ImportWarnings()
    let added = try await library.importFile(source, orderWarning: { _ in await warnings.record() })
    #expect(await warnings.count == 1)
    #expect(try Data(contentsOf: source) == bytes)
    if mode == "dangling" {
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: order.path) == "missing")
    } else {
        #expect(try Data(contentsOf: order) == (mode == "malformed" ? Data("[".utf8) : saved))
    }
    let restarted = try await ProfileLibrary(directory: directory).load()
    #expect(restarted.profiles.filter { $0.id != added.id } == before)
    #expect(restarted.profiles.filter { $0.id == added.id } == [added])
}

@Test func failedProfileWriteDoesNotReserveOrderPosition() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    // Leave room for UUID.tmp and its NUL, but not the extra byte in UUID.conf.
    let length = Int(PATH_MAX) - "/00000000-0000-0000-0000-000000000000.tmp".utf8.count - 1
    let resolved = try #require(realpath(root.path, nil))
    defer { free(resolved) }
    var path = String(cString: resolved)
    while length - path.utf8.count > 240 { path += "/" + String(repeating: "a", count: 199) }
    path += "/" + String(repeating: "a", count: length - path.utf8.count - 1)
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let library = ProfileLibrary(directory: directory)
    let order = directory.appending(path: "order.json")
    let saved = try JSONEncoder().encode([UUID()])
    try saved.write(to: order, options: .atomic)
    let draft = try ConfigDocument.new(name: "Third", key: "ss://third")
    _ = await confirmation("Staging succeeded before the link failure") { validated in
        await #expect(throws: CocoaError(.fileWriteUnknown)) {
            try await library.add(draft, orderWarning: { _ in Issue.record("Order attempted before commit") }) { staged in
                validated()
                #expect(try Data(contentsOf: staged) == Data(draft.text.utf8))
                let destination = staged.deletingPathExtension().appendingPathExtension("conf")
                let result = link(staged.path, destination.path)
                let failure = errno
                #expect(result == -1)
                #expect(failure == ENAMETOOLONG)
                try Data(contentsOf: order).write(to: order, options: .atomic)
            }
        }
    }
    #expect(try preservationFiles(in: directory) == ["order.json": saved])
}

@Test(arguments: ["replace", "occupied", "sameBytes", "openWriter", "failure"])
func deletionRechecksMovedFileAndNeverOverwritesNewEntry(_ mode: String) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let url = await library.file(for: first.id)
    let order = root.appending(path: "order.json")
    let savedOrder = try Data(contentsOf: order)
    let original = try Data(contentsOf: url)
    let edited = original + Data("# Concurrent edit\n".utf8)
    let replacement = mode == "sameBytes" ? original : original + Data("# New entry\n".utf8)
    let writer = try FileHandle(forWritingTo: url)
    defer { try? writer.close() }
    try writer.seekToEnd()

    var savedCopy: UUID?
    do {
        _ = try await library.delete(first.id, expectedOriginal: original) { point in
            switch point {
            case .compared:
                if mode == "replace" || mode == "occupied" {
                    try edited.write(to: url, options: .atomic)
                }
            case .verified, .restoring: break
            case .moved:
                if mode == "failure" { throw CocoaError(.fileWriteUnknown) }
                if mode == "openWriter" { try writer.write(contentsOf: Data("# Concurrent edit\n".utf8)) }
                if mode == "occupied" || mode == "sameBytes" {
                    try replacement.write(to: url, options: .withoutOverwriting)
                }
            }
        }
        Issue.record("A conflicted deletion must not return an undo entry")
    } catch ProfileDeletionError.conflict(let copy) {
        #expect(mode != "failure")
        savedCopy = copy
    } catch let error as CocoaError {
        #expect(mode == "failure" && error.code == .fileWriteUnknown)
    }

    let restarted = try await ProfileLibrary(directory: root).load()
    #expect(try Data(contentsOf: order) == savedOrder)
    if mode == "occupied" || mode == "sameBytes" {
        let copy = try #require(savedCopy)
        let copyURL = await library.file(for: copy)
        #expect(try Data(contentsOf: copyURL) == (mode == "occupied" ? edited : original))
        #expect(restarted.profiles.map(\.id) == profiles.map(\.id) + [copy])
        await #expect(throws: ProfileError.duplicate("Profile")) { try await library.restore(first) }
        #expect(try Data(contentsOf: url) == replacement)
    } else {
        #expect(savedCopy == nil)
        #expect(restarted.profiles.map(\.id) == profiles.map(\.id))
        #expect(try Data(contentsOf: url) == (mode == "failure" ? original : edited))
    }
}

private func preservationInode(_ url: URL) throws -> ino_t {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
    return info.st_ino
}

@Test func identicalReplacementIsRestoredWithItsOwnInode() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let url = await library.file(for: first.id)
    let before = try preservationFiles(in: root)
    let bytes = try Data(contentsOf: url)
    let replacement = root.appending(path: "replacement")
    try bytes.write(to: replacement)
    let inode = try preservationInode(replacement)
    #expect(try preservationInode(url) != inode)

    await #expect {
        try await library.delete(first.id, expectedOriginal: bytes) { point in
            if case .compared = point {
                guard rename(replacement.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    } throws: { error in
        if case ProfileDeletionError.conflict(savedCopy: nil) = error { return true }
        return false
    }
    #expect(try preservationInode(url) == inode)
    #expect(try preservationFiles(in: root) == before)
}

@Test(arguments: ["vanish", "vanishDuringRollback", "replaceAfterVerification"])
func lostMovedIdentityDoesNotAdvertiseAnUnconfirmedCopy(_ mode: String) async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await populatedPreservationLibrary(at: root)
    let profiles = try await library.load().profiles
    let first = try #require(profiles.first)
    let before = try preservationFiles(in: root)
    let bytes = Data(first.document.text.utf8)
    let incoming = bytes + Data("# Incoming\n".utf8)
    await #expect {
        try await library.delete(first.id, expectedOriginal: bytes) { point in
            switch (point, mode) {
            case (.moved, "vanishDuringRollback"):
                throw CocoaError(.fileWriteUnknown)
            case (.moved, "vanish"), (.restoring, "vanishDuringRollback"), (.verified, "replaceAfterVerification"):
                let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
                let name = try #require(names.first { before[$0] == nil && $0.hasSuffix(".conf") })
                let copy = root.appending(path: name)
                if mode.hasPrefix("vanish") {
                    try FileManager.default.removeItem(at: copy)
                } else {
                    try incoming.write(to: copy, options: .atomic)
                }
            default: break
            }
        }
    } throws: { error in
        if case ProfileDeletionError.conflict(savedCopy: nil) = error { return true }
        return false
    }
    let after = try preservationFiles(in: root)
    #expect(after["order.json"] == before["order.json"])
    #expect(after[first.id.uuidString + ".conf"] == nil)
    #expect(after.values.contains(incoming) == (mode == "replaceAfterVerification"))
    let restarted = try await ProfileLibrary(directory: root).load()
    #expect(restarted.profiles.count == (mode == "replaceAfterVerification" ? 2 : 1))
}

@Test func importedFileSnapshotSurvivesRejectedEditAndReopen() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source.conf")
    let key = root.appending(path: "fixture.key")
    let directory = root.appending(path: "profiles")
    let sourceBytes = Data("\u{FEFF}[Profile]\r\nVersion = 1\r\nName = Fixture\r\n[AccessKey]\r\nFile = fixture.key\r\n# Keep this comment\r\n".utf8)
    let keyBytes = Data("ss://fixture\r\n".utf8)
    try sourceBytes.write(to: source)
    try keyBytes.write(to: key)
    let library = ProfileLibrary(directory: directory)
    let snapshot = try await library.importFile(source)
    let saved = Data(snapshot.document.text.utf8)
    #expect(try Data(contentsOf: key) == keyBytes)
    #expect(try Data(contentsOf: source) == sourceBytes)
    try FileManager.default.removeItem(at: key)

    let reopened = ProfileLibrary(directory: directory)
    #expect(try await reopened.load().profiles == [snapshot])
    var draft = snapshot
    draft.document.set("Profile", "Name", "Edited")
    let edit = draft
    await #expect(throws: ProfileError.invalid("Fixture validation")) {
        try await reopened.update(edit, expectedOriginal: saved) { _ in
            throw ProfileError.invalid("Fixture validation")
        }
    }
    #expect(try await ProfileLibrary(directory: directory).load().profiles == [snapshot])

    try await reopened.update(edit, expectedOriginal: saved) { staged in
        let validated = try ConfigDocument(data: ConfigDocument.readLimited(staged))
        try validated.validateLocally()
        #expect(validated.accessKey == "ss://fixture")
        #expect(validated.value("AccessKey", "File") == nil)
    }
    #expect(try await ProfileLibrary(directory: directory).load().profiles == [edit])
    #expect(try Data(contentsOf: source) == sourceBytes)
    #expect(edit.document.text.contains("# Keep this comment\r\n"))
}

@Test func oversizedFileExpansionDoesNotChangeDraft() throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let key = root.appending(path: "fixture.key")
    let keyText = "ss://" + String(repeating: "a", count: ConfigDocument.sizeLimit - 5)
    try Data(keyText.utf8).write(to: key)
    let original = "[Profile]\nVersion = 1\nName = Fixture\n[AccessKey]\nFile = fixture.key\n"
    var draft = try ConfigDocument(original)
    #expect(throws: ProfileError.tooLarge) {
        try draft.inlineFile(relativeTo: root.appending(path: "fixture.conf"))
    }
    #expect(draft.text == original)
}

@Test func selectedKeyFileReplacesOnlyLegacyFileSource() throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let key = root.appending(path: "picked.key")
    let uri = "vless://fixture@example.test:443?type=ws&security=tls&future=%2F#test"
    let bytes = Data(("\u{FEFF}" + uri + "\r\n").utf8)
    try bytes.write(to: key)
    let original = "\u{FEFF}[Profile]\r\nVersion = 1\r\nName = Fixture\r\n[AccessKey]\r\n# Keep\r\nFile = old.key\r\n[Future]\r\nValue = opaque"
    let legacy = try ConfigDocument(original)
    var draft = legacy
    try draft.inlineFile(from: key)
    let reopened = try ConfigDocument(draft.text)
    try reopened.validateLocally()
    #expect(reopened.source == "Key")
    #expect(reopened.accessKey == uri)
    #expect(reopened.text == original.replacingOccurrences(of: "File = old.key", with: "Key = " + uri))
    #expect(try Data(contentsOf: key) == bytes)
    #expect(legacy.text == original)

    let ambiguousText = original.replacingOccurrences(of: "File = old.key", with: "File = old.key\r\nKey = ss://other")
    var ambiguous = try ConfigDocument(ambiguousText)
    #expect(throws: ProfileError.invalid("AccessKey")) { try ambiguous.inlineFile(from: key) }
    #expect(ambiguous.text == ambiguousText)
    var failed = legacy
    #expect(throws: ProfileError.unreadableKey) { try failed.inlineFile(from: root) }
    #expect(failed.text == original)
}

@Test func selectedLegacyKeyFileSurvivesLibrarySaveAndReopen() async throws {
    let root = try privatePreservationRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "profiles")
    let source = root.appending(path: "legacy.conf")
    let key = root.appending(path: "legacy.key")
    let id = UUID()
    let managed = directory.appending(path: id.uuidString + ".conf")
    let uri = "ss://YWVzLTEyOC1nY206Zml4dHVyZQ@example.test:8388/?future=%2F#test"
    let keyBytes = Data(("\u{FEFF}" + uri + "\r\n").utf8)
    let original = "\u{FEFF}[Profile]\r\nVersion = 1\r\nName = Fixture\r\n[AccessKey]\r\nFile = legacy.key\r\n# Keep this comment"
    let sourceBytes = Data(original.utf8)
    let expectedBytes = Data(original.replacingOccurrences(of: "File = legacy.key", with: "Key = " + uri).utf8)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    try sourceBytes.write(to: source)
    try FileManager.default.copyItem(at: source, to: managed)
    try keyBytes.write(to: key)

    let library = ProfileLibrary(directory: directory)
    let legacy = try await library.load()
    var draft = try #require(legacy.profiles.first)
    #expect(draft.id == id)
    #expect(draft.document.source == "File")
    try draft.document.inlineFile(from: key)
    #expect(try Data(contentsOf: managed) == sourceBytes)

    try await library.update(draft, expectedOriginal: sourceBytes) { staged in
        let stagedBytes = try ConfigDocument.readLimited(staged)
        try ConfigDocument(data: stagedBytes).validateLocally()
        #expect(stagedBytes == expectedBytes)
    }

    let reopened = try await ProfileLibrary(directory: directory).load()
    #expect(reopened.profiles == [draft])
    let saved = try #require(reopened.profiles.first)
    #expect(saved.document.source == "Key")
    #expect(saved.document.accessKey == uri)
    #expect(try Data(contentsOf: managed) == expectedBytes)
    #expect(try Data(contentsOf: source) == sourceBytes)
    #expect(try Data(contentsOf: key) == keyBytes)
}
