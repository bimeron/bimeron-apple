import Foundation
import Testing
@testable import BimeronApp

@Test func systemTunnelAckRequiresTheRightSessionAndDisconnectedStatus() throws {
    let source = SystemTunnelAck()
    let reader = source.reader()
    let record = TunnelAck(profile_id: UUID(), attempt_id: UUID(), instance_id: UUID(), state: .confirmed, reason: nil)
    let id = record.profile_id.uuidString
    let bytes = try JSONEncoder().encode(record)
    try source.accept(bytes, id: id)
    #expect(reader.cleanup(for: record.identity, disconnected: false) == .pending)
    #expect(reader.cleanup(for: record.identity, disconnected: true) == .confirmed)
    let other = TunnelIdentity(profileID: record.profile_id, attemptID: UUID(), instanceID: record.instance_id)
    #expect(reader.cleanup(for: other, disconnected: true) == .unknown)
    #expect(throws: (any Error).self) { try source.accept(nil, id: id) }
    #expect(reader.cleanup(for: record.identity, disconnected: true) == .unknown)
    #expect(throws: (any Error).self) { try source.accept(bytes, id: UUID().uuidString) }
    #expect(throws: (any Error).self) { try source.accept(Data(repeating: 0, count: 1025), id: id) }
    #expect(throws: (any Error).self) { try reader.options(for: nil, initial: true) }
}

@MainActor @Test func systemTunnelRequiresInstallationBeforeActivation() {
    let state = SystemTunnelActivation(bundle: .main)
    #expect(state.phase == .install)
    #expect(!state.canRequest)
    state.activate()
    #expect(state.phase == .install)
}

@Test func systemTunnelMissingRecordRequiresPendingAdmission() throws {
    let source = SystemTunnelAck()
    let reader = source.reader()
    let id = UUID().uuidString
    #expect(throws: (any Error).self) { try source.accept(Data(), id: id) }
    #expect(!reader.hasUnadmittedInitial(configurationID: id))
    try source.accept(Data(), id: id, pending: true)
    #expect(reader.hasUnadmittedInitial(configurationID: id))
    #expect(reader.cleanup(for: nil, disconnected: true) == .unknown)
}
