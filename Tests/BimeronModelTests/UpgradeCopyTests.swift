import Foundation
import Testing
import BimeronModel

@Test func upgradeAndRollbackOnPrivateCopies() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let backup = root.appending(path: "backup")
    let candidate = root.appending(path: "candidate")
    let restored = root.appending(path: "restored")
    try files.createDirectory(at: backup, withIntermediateDirectories: true)
    let selected = UUID()
    let ids = [UUID(), selected]
    let fixture = [
        ids[0].uuidString + ".conf": "[Profile]\nVersion = 1\nName = Z\n[AccessKey]\nKey = ss://example\n",
        selected.uuidString + ".conf": "[Profile]\nVersion = 1\nName = A\n[AccessKey]\nKey = ssconf://example.invalid/list\n",
        "order.json": "[\"\(ids[0])\",\"\(selected)\"]",
        "selection.txt": selected.uuidString,
        "database.bin": "opaque fixture"
    ]
    func verifyFiles(_ directory: URL, expected: [String: String]) throws {
        let names = try files.contentsOfDirectory(atPath: directory.path)
        #expect(Set(names) == Set(expected.keys))
        for (name, value) in expected {
            #expect(try Data(contentsOf: directory.appending(path: name)) == Data(value.utf8))
        }
    }

    func readSelection(_ directory: URL, in profiles: [StoredProfile]) throws -> StoredProfile {
        let value = try String(contentsOf: directory.appending(path: "selection.txt"), encoding: .utf8)
        let id = try #require(UUID(uuidString: value))
        return try #require(profiles.first { $0.id == id })
    }

    for (name, value) in fixture {
        try Data(value.utf8).write(to: backup.appending(path: name))
    }
    try files.copyItem(at: backup, to: candidate)
    let library = ProfileLibrary(directory: candidate)
    let before = try await library.load()
    #expect(before.profiles.map(\.id) == ids)
    let profile = try readSelection(candidate, in: before.profiles)
    #expect(profile.id == selected)
    #expect(profile.document.accessKey == "ssconf://example.invalid/list")
    try profile.document.validateLocally()
    await #expect(throws: ProfileError.self) { try await library.restore(profile) }
    try verifyFiles(candidate, expected: fixture)
    _ = try await library.move(profile.id, by: -1)
    let reopened = try await ProfileLibrary(directory: candidate).load()
    #expect(reopened.profiles.map(\.id) == Array(ids.reversed()))
    #expect(try readSelection(candidate, in: reopened.profiles) == profile)
    var reordered = fixture
    reordered["order.json"] = "[\"\(selected)\",\"\(ids[0])\"]"
    try verifyFiles(candidate, expected: reordered)
    try verifyFiles(backup, expected: fixture)

    try files.copyItem(at: backup, to: restored)
    let rollback = try await ProfileLibrary(directory: restored).load()
    #expect(rollback.profiles == before.profiles)
    #expect(try readSelection(restored, in: rollback.profiles) == profile)
    try verifyFiles(restored, expected: fixture)
}
