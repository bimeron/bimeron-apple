import BimeronDaemon
import BimeronModel
import Foundation
import Testing
@testable import BimeronApp
@testable import BimeronCoreCLI

@Test @MainActor func librarySelectionSurvivesPartialReadByIdentity() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: directory)
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults)
    #expect(model.libraryState == .loading)
    await model.load()
    #expect(model.libraryState == .ready && model.profiles.isEmpty)
    let first = UUID(), second = UUID()
    let document = Data("[Profile]\nVersion = 1\nName = Twin\n[Interface]\nMode = vpn\n".utf8)
    for id in [first, second] {
        try document.write(to: await library.file(for: id))
    }
    await model.load()
    #expect(model.profiles.count == 2)
    model.selectedID = second
    try Data().write(to: directory.appending(path: "broken.conf"))
    await model.load()
    #expect(model.libraryState == .partial(1))
    #expect(model.selected?.id == second)
    try FileManager.default.removeItem(at: await library.file(for: second))
    await model.load()
    #expect(model.selectedID == nil)
    #expect(model.profiles.map(\.id) == [first])
    #expect(model.connection.state == .unknown)
}

@Test @MainActor func failedReloadRemovesHiddenProfileAndSelection() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: directory)
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults)
    await model.load()
    let id = UUID()
    try Data("[Profile]\nName = Twin\n".utf8).write(to: await library.file(for: id))
    await model.load()
    model.selectedID = id
    #expect(model.selected?.id == id)
    try FileManager.default.removeItem(at: directory)
    try Data().write(to: directory)
    await model.load()
    #expect(model.libraryState == .failed)
    #expect(model.profiles.isEmpty)
    #expect(model.selectedID == nil)
    #expect(model.action(for: id) == nil)
    #expect(!model.canDelete(id))
    #expect(!model.canAdd)
    model.performVPNAction(for: id)
    #expect(model.vpnCommand == nil)
    try FileManager.default.removeItem(at: directory)
    await model.load()
    #expect(model.libraryState == .ready)
    #expect(model.profiles.isEmpty)
    #expect(model.selectedID == nil)
    model.performVPNAction(for: id)
    #expect(model.vpnCommand == nil)
    #expect(model.connection.state == .unknown)
}

@Test @MainActor func deletionChecksOriginalBytesOnRedo() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: directory)
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults)
    let profile = try await library.add(ConfigDocument.new(name: "Twin", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388"))
    let file = await library.file(for: profile.id)
    await model.load()
    await model.delete(profile)
    await model.undoDelete()
    let replacement = Data("[Profile]\nName = Changed\n".utf8)
    try replacement.write(to: file)
    await model.redoDelete()
    #expect(try Data(contentsOf: file) == replacement)
    #expect(model.canRedoDelete)
    #expect(model.alertMessage == model.t("The profile changed. Check the refreshed list."))
    #expect(model.profiles.first?.document.name == "Changed")
    #expect(!model.canUndoDelete)
    await model.delete(profile)
    #expect(!model.canUndoDelete)
    #expect(try Data(contentsOf: file) == replacement)
}

@Test @MainActor func targetRejectsChangedDependenciesAndMissingDocument() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let key = root.appending(path: "access.key")
    let ca = root.appending(path: "ca.pem")
    try Data("ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388".utf8).write(to: key)
    try Data("first".utf8).write(to: ca)
    let document = try ConfigDocument("[Profile]\nVersion = 1\nName = Twin\n[AccessKey]\nFile = access.key\nCAFile = ca.pem\n[Interface]\nMode = vpn\n")
    let profile = StoredProfile(document: document)
    let file = root.appending(path: profile.id.uuidString + ".conf")
    try Data(document.text.utf8).write(to: file)
    let target = try await VPNTarget(profile: profile, file: file)
    try await target.revalidate()
    try Data("other".utf8).write(to: ca)
    await #expect(throws: EditorSaveError.self) { try await target.revalidate() }
    try FileManager.default.removeItem(at: key)
    await #expect(throws: (any Error).self) { try await target.revalidate() }
    try FileManager.default.removeItem(at: file)
    await #expect(throws: (any Error).self) { try await target.revalidate() }
}

@Test(arguments: ["delete", "redo", "cycle"])
@MainActor func deletionHistoryKeepsTheLoadedOrRestoredInode(scenario: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: directory)
    let original = try await library.add(ConfigDocument.new(name: "Fixture", key: "socks5://localhost:1080"))
    let file = await library.file(for: original.id)
    let executable = directory.appending(path: "fake-core")
    try Data("#!/bin/sh\ntest \"$1\" = validate\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Deletion history must not contact a daemon")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Deletion history must not launch Core") })
    try #require(!connection.usesPacketTunnel)
    let model = AppModel(library: library, coreCLI: CoreCLI(testShellScript: executable, timeout: .seconds(2)),
                         defaults: settings.defaults, connection: connection)
    await model.load(selecting: original.id)
    let loaded = try #require(model.selected)

    if scenario == "cycle" {
        var edited = loaded
        edited.document.set("Profile", "Name", "Edited fixture")
        try #require(await model.save(edited, original: loaded))
    }

    if scenario == "delete" {
        let bytes = try Data(contentsOf: file)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        try bytes.write(to: file, options: .atomic)
        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        try #require(before != nil && after != nil && before != after)
        await model.delete(loaded)
        #expect(!model.canUndoDelete)
        #expect(!model.canRedoDelete)
        #expect(model.alertMessage == model.t("The profile changed. Check the refreshed list."))
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == after)
        return
    }

    let saved = try #require(model.selected)
    let bytes = try Data(contentsOf: file)
    await model.delete(saved)
    #expect(model.canUndoDelete)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    await model.undoDelete()
    #expect(model.canRedoDelete)
    #expect(try Data(contentsOf: file) == bytes)

    if scenario == "redo" {
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        try bytes.write(to: file, options: .atomic)
        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        try #require(before != nil && after != nil && before != after)
        await model.load(selecting: original.id)
        await model.redoDelete()
        #expect(model.canRedoDelete)
        #expect(!model.canUndoDelete)
        #expect(model.alertMessage == model.t("The profile changed. Check the refreshed list."))
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == after)
    } else {
        for _ in 0..<2 {
            await model.redoDelete()
            #expect(model.canUndoDelete)
            #expect(!model.canRedoDelete)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            await model.undoDelete()
            #expect(model.canRedoDelete)
            #expect(model.selected?.document.name == "Edited fixture")
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
