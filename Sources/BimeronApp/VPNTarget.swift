import BimeronDaemon
import BimeronModel
import CryptoKit
import Foundation

/// Capture the library document and its dependencies before interrupting an active tunnel.
struct VPNTarget: Equatable, Sendable {
    let profile: StoredProfile
    let file: URL
    let prepared: Data
    private let dependencies: [SHA256.Digest]
    var original: Data { Data(profile.document.text.utf8) }

    init(profile: StoredProfile, file: URL, deadline: TunnelDeadline = .init(end: nil)) async throws {
        self.profile = profile
        self.file = file
        try deadline.check()
        prepared = try PacketTunnelController.profile(at: file, expected: Data(profile.document.text.utf8)).data
        try deadline.check()
        var document = try ConfigDocument(data: prepared)
        try Self.validateNetwork(document)
        document.resolveFileReferences(relativeTo: file)
        dependencies = try ["IdentityFile", "KnownHostsFile", "CAFile"].compactMap { key in
            guard let path = document.value("AccessKey", key), !path.isEmpty else { return nil }
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw ProfileError.unreadableKey
            }
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount: 65536), !data.isEmpty {
                try deadline.check()
                hash.update(data: data)
            }
            try deadline.check()
            return hash.finalize()
        }
    }

    static func validateNetwork(_ document: ConfigDocument) throws {
        // Use the materialized fields that the provider will receive.
        let fields = document.isWireGuard ? Dictionary(uniqueKeysWithValues:
            ["Address", "DNS", "MTU"].compactMap { key in
                document.value("AccessKey", key).map { ("Interface/" + key, $0) }
            }) : nil
        let draft = NetworkDraft(document, wireGuardFields: fields)
        let allowed = NetworkDraft.allowedIPMatcher(document.value("AccessKey", "AllowedIPs"))
        if let blocker = draft.launchBlocker(allowedIP: allowed) { throw blocker }
    }

    func revalidate(deadline: TunnelDeadline = .init(end: nil)) async throws {
        guard try await Self(profile: profile, file: file, deadline: deadline) == self else { throw EditorSaveError.staleOriginal }
    }
}

struct VPNProfileOwnership: Equatable {
    let libraryID: UUID
    let identity: TunnelIdentity

    static func confirmed(libraryID: UUID?, identity: TunnelIdentity?, configurationID: String?) -> Self? {
        guard let libraryID, let identity, configurationID == identity.profileID.uuidString else { return nil }
        return Self(libraryID: libraryID, identity: identity)
    }
}

@MainActor protocol VPNCommands: AnyObject {
    var retryTarget: PacketTunnelRetryTarget? { get }
    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws
    var state: LifecycleState { get }
    var stopTarget: TunnelStopTarget? { get }
    var active: Bool { get }
    var activeProfileID: UUID? { get }
    var profileOwnership: VPNProfileOwnership? { get }
    var identity: TunnelIdentity? { get }
    var recoveryReasonKey: String? { get }
    var canStart: Bool { get }
    var canStop: Bool { get }
    var reachable: Bool { get }
    var usesPacketTunnel: Bool { get }
    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws
    func recoverVPN() async throws
    func start(file: URL, libraryID: UUID, original: Data, prepared: Data, predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant?) async throws
    func stopForQuit(timeout: Duration, expected: TunnelStopTarget?) async -> String?
}

extension VPNCommands {
    var profileOwnership: VPNProfileOwnership? { nil }
    var state: LifecycleState { .unknown }
}

extension CoreConnection: VPNCommands {}
