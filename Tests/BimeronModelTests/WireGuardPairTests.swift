import Foundation
import Testing
import BimeronModel

@Test(arguments: ["", "Jc = 4\r\nJmin = 40\r\nJmax = 70\r\n"])
func wireGuardPairPublishesOnlyAfterValidation(_ awgFields: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = ProfileLibrary(directory: directory)
    let wrapper = try ConfigDocument("[Profile]\nVersion = 1\nName = Fixture\n[Routing]\nDefault = direct\n")
    let source = "[Interface]\r\nPrivateKey = fixture-private\r\nAddress = 192.0.2.2/32\r\n"
        + awgFields + "[Peer]\r\nPublicKey = fixture-peer\r\nEndpoint = 192.0.2.1:51820\r\n"
        + "AllowedIPs = 192.0.2.0/24\r\n"
    let before = Data(source.utf8)
    let after = Data(source.replacingOccurrences(of: ":51820", with: ":51821").utf8)
    let fields = ["Type": "wireguard", "PrivateKey": "fixture"]
    let original = try await library.saveWireGuard(wrapper, source: before, fields: fields, orderWarning: { _ in }) { _ in }
    let file = await library.file(for: original.id)
    let oldPeer = try #require(try WireGuardPair.companion(for: original.document, beside: file))
    #expect(try WireGuardPair.read(oldPeer) == before)
    #expect(original.document.value("Routing", "Default") == "direct")
    #expect(original.document.value("AccessKey", "Type") == "wireguard")

    await #expect(throws: EditorSaveError.self) {
        try await library.saveWireGuard(original.document, source: after, fields: fields, original: original,
                                        expectedSource: before, orderWarning: { _ in }) { _ in
            throw EditorSaveError.changedStaging
        }
    }
    #expect(try ConfigDocument.readLimited(file) == Data(original.document.text.utf8))
    #expect(try WireGuardPair.read(oldPeer) == before)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".wg") }.count == 1)

    await #expect(throws: EditorSaveError.self) {
        try await library.saveWireGuard(original.document, source: after, fields: fields, original: original,
                                        expectedSource: Data(), orderWarning: { _ in }) { _ in }
    }
    #expect(try ConfigDocument.readLimited(file) == Data(original.document.text.utf8))

    let edited = try await library.saveWireGuard(original.document, source: after, fields: fields, original: original,
                                                  expectedSource: before, orderWarning: { _ in }) { _ in }
    let newPeer = try #require(try WireGuardPair.companion(for: edited.document, beside: file))
    #expect(newPeer != oldPeer)
    #expect(try WireGuardPair.read(newPeer) == after)
    let reopened = try #require(try await ProfileLibrary(directory: directory).load().profiles.first)
    #expect(reopened == edited)
    let reopenedPeer = try #require(try WireGuardPair.companion(for: reopened.document, beside: file))
    #expect(try WireGuardPair.read(reopenedPeer) == after)
}


@Test func wireGuardLinkedSourceMustStayInTheImportDirectory() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let target = directory.appending(path: "nested/office.wg")
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("fixture".utf8).write(to: target)
    let profile = directory.appending(path: "office.conf")
    let conf = try ConfigDocument("[AccessKey]\nFile = nested/office.wg\n")
    #expect(try WireGuardPair.linkedSource(conf, beside: profile) == target.resolvingSymlinksInPath())
    let escape = try ConfigDocument("[AccessKey]\nFile = ../office.wg\n")
    #expect(throws: ProfileError.self) { try WireGuardPair.linkedSource(escape, beside: profile) }
}

@Test func materializedWireGuardReopensInForm() throws {
    let source = try ConfigDocument("[Profile]\nVersion = 1\nName = Fixture\n")
    let id = UUID()
    let persisted = try WireGuardPair.materialize(source, fields: [
        "Type": "wireguard", "PrivateKey": "fixture", "AllowedIPs": "192.0.2.0/24"
    ], source: id)
    let reopened = try ConfigDocument(data: Data(persisted.text.utf8))
    #expect(reopened.formEditingIssue == nil)
    #expect(reopened.text == persisted.text)
    #expect(reopened.value("AccessKey", "AllowedIPs") == "192.0.2.0/24")
    var ambiguous = reopened
    ambiguous.set("AccessKey", "Key", "https://example.invalid")
    #expect(ambiguous.formEditingIssue != nil)
}
