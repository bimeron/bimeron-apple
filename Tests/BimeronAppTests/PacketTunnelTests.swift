import Foundation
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
