import BimeronModel
import Foundation
import Darwin
import NetworkExtension
import Testing
@testable import BimeronApp

@Test @MainActor func packetTunnelUsesProfileNameAndSafeFallback() {
    #expect(PacketTunnelController.displayName("  a38030401a_cf  ") == "a38030401a_cf")
    #expect(PacketTunnelController.displayName("Тест VPN") == "Тест VPN")
    #expect(PacketTunnelController.displayName("  ") == "Bimeron")
    #expect(PacketTunnelController.displayName("bad\u{0}name") == "Bimeron")
}

@Test @MainActor func packetTunnelMapsSystemLifecycle() {
    #expect(PacketTunnelController.lifecycle(.invalid) == .stopped)
    #expect(PacketTunnelController.lifecycle(.disconnected) == .stopped)
    #expect(PacketTunnelController.lifecycle(.connecting) == .connecting)
    #expect(PacketTunnelController.lifecycle(.connected) == .connected)
    #expect(PacketTunnelController.lifecycle(.reasserting) == .reconnecting)
    #expect(PacketTunnelController.lifecycle(.disconnecting) == .stopping)
}

@Test @MainActor func packetTunnelInlinesFileKeyWithoutChangingSource() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let key = "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388"
    try Data(key.utf8).write(to: directory.appending(path: "secret.key"))
    let source = "[Profile]\nVersion = 1\nName = Test_cf\n[AccessKey]\nFile = secret.key\n[Interface]\nMode = vpn\nKillSwitch = false\n"
    let file = directory.appending(path: "profile.conf")
    try Data(source.utf8).write(to: file)
    let profile = try PacketTunnelController.profile(at: file)
    #expect(profile.name == "Test_cf")
    let imported = String(decoding: profile.data, as: UTF8.self)
    #expect(imported.contains(key))
    #expect(!imported.contains("File ="))
    #expect(try String(contentsOf: file, encoding: .utf8) == source)
    try Data(source.replacingOccurrences(of: "KillSwitch = false", with: "KillSwitch = true").utf8).write(to: file)
    #expect(throws: (any Error).self) { try PacketTunnelController.profile(at: file) }
}

@Test func packetTunnelRejectsNamedPipesAsProfileOrKey() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pipe = directory.appending(path: "key")
    try #require(mkfifo(pipe.path, 0o600) == 0)
    await #expect(throws: (any Error).self) {
        try await PacketTunnelController.prepareProfile(at: pipe)
    }
    let file = directory.appending(path: "profile.conf")
    try Data("[Profile]\nVersion = 1\nName = Fixture\n[AccessKey]\nFile = key\n[Interface]\nMode = vpn\n".utf8).write(to: file)
    await #expect(throws: ProfileError.unreadableKey) {
        try await PacketTunnelController.prepareProfile(at: file)
    }
}

@Test func providerStartupReasonUsesOnlyAllowlistedCode() {
    let code = "ssconf_redirect_consent_required"
    let fallback = "The system VPN session ended with an error. Try Start again."
    func error(domain: String = "Bimeron", number: Int = 6, wireCode: String? = nil) -> NSError {
        var info = [NSLocalizedDescriptionKey: "Fixture private detail"]
        info["BimeronCoreErrorCode"] = wireCode
        return NSError(domain: domain, code: number, userInfo: info)
    }

    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let replacement = TunnelIdentity(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID)
    func reason(_ error: NSError, current: TunnelIdentity? = nil) -> String {
        PacketTunnelController.disconnectReason(for: error, expected: owner, current: current ?? owner)
    }
    #expect(reason(error(wireCode: code)) ==
            "The access key requires permission to redirect. Review the redirect before connecting again.")
    #expect(reason(error(wireCode: code), current: replacement) == fallback)
    #expect(PacketTunnelController.disconnectReason(for: error(wireCode: code), expected: nil, current: nil) == fallback)
    #expect(reason(error(domain: "other", wireCode: code)) == fallback)
    #expect(reason(error(number: 7, wireCode: code)) == fallback)
    #expect(reason(error(wireCode: "unrecognized")) == fallback)
    #expect(reason(error()) == fallback)
}
