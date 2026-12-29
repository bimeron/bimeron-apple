import BimeronDaemon
import BimeronModel
import BimeronSSHAuth
import Foundation
@preconcurrency import NetworkExtension

/// Owns only this app's VPN configuration; other VPNs are never stopped here.
@MainActor final class PacketTunnelController {
    private let providerID: String
    private var statisticsGeneration = 0
    private var manager: NETunnelProviderManager?
    private(set) var state: LifecycleState = .unknown
    private(set) var reachable = false
    private(set) var profileName: String?
    var configurationID: String? { configuration?["profile_id"] as? String }
    var activeProfileID: UUID? {
        guard active, let value = configuration?["library_profile_id"] as? String else { return nil }
        return UUID(uuidString: value)
    }
    private var configuration: [String: Any]? {
        (manager?.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
    }
    private(set) var reason: String?
    var active: Bool { [.starting, .connecting, .connected, .reconnecting, .stopping].contains(state) }

    // Shipping builds leave startup enrollment and provider jobs disabled.
    private static let enableDevProviderDiagnostics = false
    private let diagnosticsStartup = ProviderDiagnosticsStartup(enabled: enableDevProviderDiagnostics)
    private var diagnosticsCapability: VPNDiagnosticsProviderTransport.Capability?
    private(set) var diagnosticsSession: VPNDiagnosticsSession?
    private(set) var providerLatency: ProviderLatencyWire?
    private var promptStartup = ProviderPromptStartup()
    private let verifiedPromptOwner: () -> ProviderPromptChannel.OwnerProof?
    private var activePromptChannel: ProviderPromptChannel?

    private let systemAck: SystemTunnelAck?
    private let reader: TunnelAckReader
    private(set) var identity: TunnelIdentity?
    private(set) var cleanup: PacketTunnelCleanup?
    private(set) var cleanupBlocker: TunnelCleanupBlocker?
    private var stopping: TunnelStopTarget?
    private(set) var stopTarget: TunnelStopTarget?
    private let issueTicket: (String) throws -> Void
    private var refreshGeneration = 0
    private(set) var operationStage: TunnelOperationDiagnostic.Stage = .managers
    private(set) var disconnectDiagnostic: String?
    private var recoveredSave: TunnelStopTarget?
    private var initialConfigurationID: String?
    private var retiredProfiles: (successor: String, ids: Set<String>)?
    private var stagedSave: TunnelStopTarget? {
        reader.savedPredecessor(configurationID: configurationID,
                                marker: configuration?["stop_predecessor_id"] as? Data,
                                disconnected: manager?.connection.status == .disconnected)
    }

    func isConnected(to expected: TunnelIdentity) -> Bool {
        reader.acceptsStatus(for: expected, configurationID: configurationID,
                             connected: manager?.connection.status == .connected)
    }

    init(bundleID: String, reader: TunnelAckReader = .sharedGroup(),
         issueTicket: @escaping (String) throws -> Void = TunnelAckReader.issueTicket,
         verifiedPromptOwner: @escaping () -> ProviderPromptChannel.OwnerProof? = { nil }) {
        let direct = Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String == "system-extension"
        let ack = direct ? SystemTunnelAck() : nil
        systemAck = ack
        self.issueTicket = direct ? { _ in } : issueTicket
        self.verifiedPromptOwner = verifiedPromptOwner
        providerID = bundleID + ".packet"
        self.reader = ack?.reader() ?? reader
    }

    private func matchingRecord() -> TunnelAck? {
        guard let record = try? reader.current(),
              record.profile_id.uuidString == configurationID else { return nil }
        return record
    }

    private func observeCleanup() {
        observeCleanup(hasManager: manager != nil, configurationID: configurationID, active: active,
                       disconnected: manager?.connection.status == .disconnected,
                       staged: stagedSave, stopping: stopping)
    }

    // Shared by native refresh and isolated controller tests.
    func observeCleanup(hasManager: Bool, configurationID: String?, active: Bool, disconnected: Bool,
                        staged: TunnelStopTarget?, stopping: TunnelStopTarget?) {
        let ownership = reader.ownership(hasManager: hasManager, configurationID: configurationID)
        let record = ownership.record
        cleanupBlocker = ownership.blocker
        if let record, record.profile_id.uuidString == initialConfigurationID {
            initialConfigurationID = nil
        }
        if let retiredProfiles, let record, record.profile_id.uuidString == retiredProfiles.successor {
            self.retiredProfiles = nil
            for id in retiredProfiles.ids { PacketTunnelProfileStore.remove(id) }
        }
        identity = active && record?.state == .active ? record?.identity : nil
        stopTarget = configurationID.map { TunnelStopTarget(configurationID: $0, identity: record?.identity) }
        if !hasManager, reader.hasStaleRecordWithoutManager() {
            identity = nil
            stopTarget = nil
            cleanupBlocker = nil
            cleanup = nil
            reason = nil
            return
        }
        if disconnected, reader.hasUnadmittedInitial(configurationID: configurationID) {
            identity = nil
            stopTarget = nil
            cleanupBlocker = nil
            cleanup = nil
            reason = nil
            return
        }
        if let staged {
            stopTarget = staged
            cleanupBlocker = nil
            cleanup = recoveredSave == staged ? .confirmed : .unknown
        } else if let stopping, stopping.configurationID != configurationID || stopping.identity != record?.identity {
            cleanupBlocker = cleanupBlocker ?? .ownerUnverified
            cleanup = .unknown
        } else if cleanupBlocker != nil {
            cleanup = .unknown
        } else if let stopping {
            cleanup = reader.cleanup(for: stopping.identity, disconnected: disconnected)
        } else if active || !hasManager {
            cleanup = nil
        } else {
            cleanup = reader.cleanup(for: record?.identity, disconnected: disconnected)
        }
        if let cleanupBlocker { reason = cleanupBlocker.reasonKey }
    }

    func result(for expected: TunnelIdentity?) -> PacketTunnelCleanup {
        guard reachable, let expected, configurationID == expected.profileID.uuidString else { return .unknown }
        return reader.cleanup(for: expected, disconnected: manager?.connection.status == .disconnected)
    }

    nonisolated static func displayName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.rangeOfCharacter(from: .controlCharacters) != nil ? "Bimeron" : name
    }

    nonisolated static func profile(at file: URL, expected: Data? = nil) throws -> (data: Data, name: String) {
        let source = try ConfigDocument.readLimited(file)
        guard expected == nil || source == expected else { throw EditorSaveError.staleOriginal }
        var document = try ConfigDocument(data: source)
        try document.inlineFile(relativeTo: file)
        try document.validateLocally()
        guard document.mode == "vpn",
              document.value("Interface", "KillSwitch")?.lowercased() != "true",
              !document.hasSection("IKEv2") else { throw CocoaError(.featureUnsupported) }
        return (Data(document.text.utf8), displayName(document.name))
    }

    nonisolated static func prepareProfile(at file: URL, expected: Data? = nil) async throws -> (data: Data, name: String) {
        try await Task.detached { try profile(at: file, expected: expected) }.value
    }

    func refresh(startDeadline: TunnelDeadline? = nil) async throws {
        operationStage = .managers
        disconnectDiagnostic = nil
        refreshGeneration += 1
        let generation = refreshGeneration
        reachable = false
        identity = nil
        cleanup = .unknown
        cleanupBlocker = nil
        defer {
            if generation == refreshGeneration, !reachable {
                revokeDiagnostics()
                revokeProviderPromptChannel()
            }
        }
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        try Task.checkCancellation()
        guard generation == refreshGeneration else { throw CancellationError() }
        let matches = managers.filter {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        }
        guard matches.count <= 1 else { throw CocoaError(.validationMultipleErrors) }
        manager = matches.first
        if let systemAck {
            if let session = manager?.connection as? NETunnelProviderSession, let id = configurationID {
                // Avoid waking a stopped provider every second once its final receipt is known.
                if session.status != .disconnected || matchingRecord()?.state != .confirmed {
                    systemAck.invalidate()
                    operationStage = .credential
                    let credential = try systemAck.credential(for: id)
                    operationStage = .acknowledgement
                    let reply = try await SystemTunnelAck.readReply(startDeadline: startDeadline) { end in
                        try await send(Data("ack-v1:".utf8) + credential.token, to: session, until: end)
                    }
                    try Task.checkCancellation()
                    guard generation == refreshGeneration else { throw CancellationError() }
                    try systemAck.accept(reply, id: id, pending: credential.pending)
                    if credential.pending, reply?.isEmpty == false {
                        try PacketTunnelProfileStore.write("system-ack-" + id, credential.token)
                    }
                }
            } else if manager == nil {
                try systemAck.accept(nil, id: nil)
            } else {
                throw TunnelBarrierError.unconfirmed
            }
        }
        reachable = true
        state = Self.lifecycle(manager?.connection.status ?? .disconnected)
        _ = refreshProviderPromptChannel()
        if let enrollment = diagnosticsStartup.current {
            if let session = manager?.connection,
               diagnosticsStartup.matches(enrollment, configurationID: configurationID, session: session),
               state == .connected || state == .connecting {
                // The provider may still be admitting the submitted startup.
            } else {
                revokeDiagnostics()
            }
        }
        profileName = manager?.localizedDescription
        if systemAck != nil, let name = profileName, name.hasPrefix("Bimeron Direct — ") {
            profileName = String(name.dropFirst("Bimeron Direct — ".count))
        }
        reason = nil
        if let id = initialConfigurationID, configurationID == id,
           (manager?.connection.status == .disconnected || manager?.connection.status == .invalid),
           (try? reader.hasUnadmittedConfiguration()) == true {
            try await removeUnadmittedInitial(id)
            observeCleanup()
            return
        }
        if state == .stopped, let connection = manager?.connection {
            let expected = matchingRecord()?.identity
            do {
                operationStage = .disconnect
                try await connection.fetchLastDisconnectError()
                try Task.checkCancellation()
                guard generation == refreshGeneration else { throw CancellationError() }
                reason = nil
            }
            catch {
                try Task.checkCancellation()
                guard generation == refreshGeneration else { throw CancellationError() }
                guard manager?.connection === connection, connection.status == .disconnected ||
                      connection.status == .invalid else { throw CancellationError() }
                state = .failed
                disconnectDiagnostic = TunnelOperationDiagnostic.failure(stage: .disconnect, error: error)
                reason = Self.disconnectReason(for: error, expected: expected,
                                               current: matchingRecord()?.identity)
            }
        }
        observeCleanup()
    }

    nonisolated static func disconnectReason(for error: Error, expected: TunnelIdentity?, current: TunnelIdentity?) -> String {
        let error = error as NSError
        // Only the provider's known startup error may select a specialized message.
        if let expected, expected == current, error.domain == "Bimeron", error.code == 6,
           error.userInfo["BimeronCoreErrorCode"] as? String == "ssconf_redirect_consent_required" {
            return "The access key requires permission to redirect. Review the redirect before connecting again."
        }
        return "The system VPN session ended with an error. Try Start again."
    }

    static func lifecycle(_ status: NEVPNStatus) -> LifecycleState {
        switch status {
        case .invalid, .disconnected: .stopped
        case .connecting: .connecting
        case .connected: .connected
        case .reasserting: .reconnecting
        case .disconnecting: .stopping
        @unknown default: .unknown
        }
    }

    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: TunnelDeadline) async throws {
        operationStage = .admission
        try deadline.check()
        try GeoTunnelAdmission.requireVerifiedAccess(for: ConfigDocument(data: prepared))
        revokeDiagnostics()
        revokeProviderPromptChannel()
        statisticsGeneration += 1
        systemAck?.invalidate()
        try await refresh(startDeadline: deadline)
        try deadline.check()
        operationStage = .predecessor
        if manager == nil, reader.hasStaleRecordWithoutManager() {
            try reader.resetStaleRecordWithoutManager()
            try deadline.check()
        }
        if let manager, manager.connection.status == .disconnected,
           let id = configurationID, reader.hasUnadmittedInitial(configurationID: id) {
            try reader.resetUnadmittedInitial(configurationID: id)
            do {
                try await manager.removeFromPreferences()
            } catch {
                try? issueTicket(id)
                throw error
            }
            self.manager = nil
            if systemAck != nil { PacketTunnelProfileStore.remove("system-ack-" + id) }
            try deadline.check()
        }
        if let target = stopTarget, target.identity != nil,
           manager?.connection.status == .disconnected,
           result(for: target.identity) != .confirmed {
            guard systemAck == nil else { throw TunnelBarrierError.unconfirmed }
            do {
                try await recover(expected: target, deadline: deadline)
            } catch {
                try await removeDisconnectedConfiguration(expected: target)
            }
            try await refresh()
            try deadline.check()
        }
        let initial = manager == nil
        let resumed = stagedSave
        let previous = predecessor ?? resumed?.identity ?? matchingRecord()?.identity
        let ready: Bool
        if let resumed {
            ready = predecessor == nil && recoveredSave == resumed
        } else if initial {
            ready = cleanup == nil && predecessor == nil
        } else {
            ready = cleanup == .confirmed && result(for: previous) == .confirmed
        }
        try deadline.check()
        guard ready,
              libraryID == UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
            throw NEVPNError(.configurationInvalid)
        }
        operationStage = .profile
        let profile = try await Self.prepareProfile(at: file, expected: original)
        try deadline.check()
        guard initial ? manager == nil : (manager?.connection.status == .disconnected &&
                (resumed == nil ? result(for: previous) == .confirmed : stagedSave == resumed)) else {
            throw TunnelBarrierError.unconfirmed
        }
        guard profile.data == prepared else { throw EditorSaveError.staleOriginal }
        let manager = manager ?? NETunnelProviderManager()
        let oldID = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["profile_id"] as? String
        let id = oldID ?? UUID().uuidString
        try deadline.check()
        operationStage = .credential
        let token = try systemAck?.credential(for: id, create: initial).token
        if systemAck == nil { try PacketTunnelProfileStore.write(id, profile.data) }
        let configuration = NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = providerID
        configuration.serverAddress = "Bimeron"
        var fields: [String: Any] = ["profile_id": id, "library_profile_id": libraryID.uuidString]
        if let previous, previous.profileID.uuidString != id {
            fields["stop_predecessor_id"] = try JSONEncoder().encode(previous)
        }
        configuration.providerConfiguration = fields
        manager.protocolConfiguration = configuration
        manager.localizedDescription = systemAck == nil ? profile.name : "Bimeron Direct — " + profile.name
        manager.isEnabled = true
        do {
            try deadline.check()
            operationStage = .save
            do { try await manager.saveToPreferences() }
            catch {
                try deadline.check()
                guard systemAck == nil, profile.name != "Bimeron" else { throw error }
                manager.localizedDescription = "Bimeron"
                try await manager.saveToPreferences()
            }
        } catch {
            if systemAck != nil, initial { PacketTunnelProfileStore.remove("system-ack-" + id) }
            PacketTunnelProfileStore.remove(id)
            throw error
        }
        self.manager = manager
        if initial { initialConfigurationID = id }
        do {
            // Reload the saved configuration before starting, as required by NE.
            try deadline.check()
            operationStage = .reload
            try await manager.loadFromPreferences()
            try deadline.check()
            guard let session = manager.connection as? NETunnelProviderSession else { throw NEVPNError(.configurationInvalid) }
            try deadline.check()
            operationStage = .revalidate
            let revalidated = try await Self.prepareProfile(at: file, expected: original)
            try deadline.check()
            guard configurationID == id, session.status == .disconnected, revalidated.data == prepared else {
                throw NEVPNError(.configurationInvalid)
            }
            operationStage = .options
            var options = try reader.options(for: previous, initial: initial)
            if let token { options["ack_token"] = token as NSData }
            options["profile_data"] = profile.data as NSData
            try deadline.check()
            guard session.status == .disconnected else { throw TunnelBarrierError.unconfirmed }
            if initial { try issueTicket(id) }
            try deadline.check()
            guard session.status == .disconnected else { throw TunnelBarrierError.unconfirmed }
            diagnosticsStartup.prepare(configurationID: id, session: session, options: &options)
            promptStartup.prepare(enabled: ProviderPromptChannel.runtimeEnabled, configurationID: id,
                                  sessionID: ObjectIdentifier(session))
            do {
                operationStage = .dispatch
                try session.startTunnel(options: options)
                systemAck?.invalidate()
            } catch {
                revokeProviderPromptChannel()
                revokeDiagnostics()
                throw error
            }
        } catch {
            if initial { try? await removeUnadmittedInitial(id) }
            throw error
        }
        // NE accepting startTunnel does not prove that the provider admitted the successor.
        retiredProfiles = (id, Set([oldID, previous?.profileID.uuidString].compactMap { $0 }).subtracting([id]))
        recoveredSave = nil
        stopTarget = nil
        identity = nil
        stopping = nil
        cleanup = nil
        state = .connecting
        profileName = systemAck == nil ? manager.localizedDescription : profile.name
        reason = nil
    }

    func stop(expected: TunnelStopTarget? = nil, deadline: TunnelDeadline = .init(end: nil)) async throws {
        guard let target = expected ?? stopTarget else { throw TunnelBarrierError.unconfirmed }
        try deadline.check()
        revokeDiagnostics()
        revokeProviderPromptChannel()
        statisticsGeneration += 1
        try await refresh()
        try deadline.check()
        guard stopTarget == target, let connection = manager?.connection else {
            throw TunnelBarrierError.unconfirmed
        }
        if connection.status == .disconnected, result(for: target.identity) == .confirmed { return }
        let sendStop = try target.requiresStop(current: stopTarget, activeIdentity: identity,
                                               alreadySent: stopping, disconnecting: connection.status == .disconnecting)
        guard active, connection.status != .disconnected, connection.status != .invalid else {
            throw TunnelBarrierError.unconfirmed
        }
        try deadline.check()
        stopping = target
        if sendStop { connection.stopVPNTunnel() }
        state = .stopping
    }

    private func removeUnadmittedInitial(_ id: String) async throws {
        guard initialConfigurationID == id, configurationID == id, let manager,
              manager.connection.status == .disconnected || manager.connection.status == .invalid else { return }
        try await manager.removeFromPreferences()
        self.manager = nil
        initialConfigurationID = nil
        retiredProfiles = nil
        if systemAck != nil { PacketTunnelProfileStore.remove("system-ack-" + id) }
        PacketTunnelProfileStore.remove(id)
        if reader.hasUnadmittedInitial(configurationID: id) {
            try reader.resetUnadmittedInitial(configurationID: id)
        }
        state = .stopped
        identity = nil
        stopTarget = nil
        cleanup = nil
        cleanupBlocker = nil
        reason = nil
    }

    private func removeDisconnectedConfiguration(expected: TunnelStopTarget) async throws {
        guard stopTarget == expected, let manager, manager.connection.status == .disconnected else {
            throw TunnelBarrierError.unconfirmed
        }
        try await manager.removeFromPreferences()
        self.manager = nil
        if let systemAck {
            PacketTunnelProfileStore.remove("system-ack-" + expected.configurationID)
            try systemAck.accept(nil, id: nil)
        }
        if reader.hasStaleRecordWithoutManager() {
            try reader.resetStaleRecordWithoutManager()
        }
    }

    func recover(expected: TunnelStopTarget, deadline: TunnelDeadline) async throws {
        try deadline.check()
        try await refresh()
        try deadline.check()
        let staged = stagedSave
        if try recoverSavedPredecessor(expected: expected, staged: staged, stopping: stopping,
                                       disconnected: manager?.connection.status == .disconnected) {
            return
        }
        let cleanup = result(for: expected.identity)
        if case .failed(let reason) = cleanup, reason == "terminal" || reason == "unknown_handle" {
            try await removeDisconnectedConfiguration(expected: expected)
            try await refresh()
            return
        }
        guard let session = manager?.connection as? NETunnelProviderSession,
              session.status == .disconnected else { throw TunnelBarrierError.unconfirmed }
        if cleanup != .confirmed {
            let request = try reader.cleanupRequest(for: expected, disconnected: session.status == .disconnected)
            try deadline.check()
            guard session.status == .disconnected else { throw TunnelBarrierError.unconfirmed }
            // Allow the provider's cleanup budget while leaving time to re-read the result.
            let replyLimit = ContinuousClock.now + .seconds(11)
            let replyDeadline = min(replyLimit, deadline.end ?? replyLimit)
            _ = try? await send(request, to: session, until: replyDeadline)
            try deadline.check()
            try await refresh()
        }
        try deadline.check()
        guard stopTarget == expected, result(for: expected.identity) == .confirmed else {
            throw TunnelBarrierError.unconfirmed
        }
    }

    // Returns true only for the already proven predecessor of an interrupted save.
    func recoverSavedPredecessor(expected: TunnelStopTarget, staged: TunnelStopTarget?,
                                 stopping: TunnelStopTarget?, disconnected: Bool) throws -> Bool {
        guard disconnected, stopTarget == expected else { throw TunnelBarrierError.unconfirmed }
        if staged == expected {
            recoveredSave = expected
            cleanup = .confirmed
            return true
        }
        guard cleanupBlocker == nil, stopping == nil || stopping == expected,
              expected.identity != nil else { throw TunnelBarrierError.unconfirmed }
        return false
    }

    func status() async throws -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession, session.status == .connected else { return nil }
        return try await send(Data("status".utf8), to: session)
    }

    func statisticsSnapshot() async throws -> Data? {
        guard let observed = identity, isConnected(to: observed), let session = manager?.connection as? NETunnelProviderSession, session.status == .connected else { return nil }
        let generation = statisticsGeneration
        let data = try await send(Data(#"{"version":1,"command":"snapshot"}"#.utf8), to: session)
        guard generation == statisticsGeneration, manager?.connection === session,
              isConnected(to: observed) else { return nil }
        try Task.checkCancellation()
        return data
    }

    private func revokeDiagnostics() {
        diagnosticsStartup.revoke()
        diagnosticsCapability = nil
        diagnosticsSession = nil
        providerLatency = nil
    }

    /// The public snapshot verifies the Core binding independently of the owner proof.
    func refreshProviderDiagnostics(publicResult: ProviderStatisticsSnapshot.Result?) async -> Data? {
        guard let enrollment = diagnosticsStartup.current else { return nil }
        guard let publicResult, publicResult.identity != nil, let owner = identity,
              let session = manager?.connection as? NETunnelProviderSession else {
            if state != .connecting { revokeDiagnostics() }
            return nil
        }
        let observedBinding = VPNCheck.Binding(instance: publicResult.instance, session: publicResult.session,
                                               attempt: publicResult.attempt)
        let generation = statisticsGeneration
        let verifiedConnection: @MainActor () -> Bool = { [weak self, weak session] in
            guard let self, let session else { return false }
            return diagnosticsStartup.matches(enrollment, configurationID: configurationID, session: session)
                && generation == statisticsGeneration && manager?.connection === session
                && identity == owner && isConnected(to: owner)
        }
        guard verifiedConnection() else {
            revokeDiagnostics()
            return nil
        }
        if let diagnosticsCapability, diagnosticsCapability.binding != observedBinding {
            revokeDiagnostics()
            return nil
        }

        let lowerSend: VPNDiagnosticsProviderTransport.Exchange = { [weak self, weak session] request in
            guard let self, let session else { throw TunnelBarrierError.unconfirmed }
            return try await send(request, to: session)
        }
        let sendOwned = Self.ownedDiagnosticsSender(ownsConnection: verifiedConnection, send: lowerSend)
        do {
            var rawSnapshot: Data?
            let capability = try await VPNDiagnosticsProviderTransport.discover(
                enableProviderJobs: Self.enableDevProviderDiagnostics, startupOwner: enrollment.owner,
                ownsConnection: verifiedConnection, sendProviderMessage: { request in
                    let response = try await sendOwned(request)
                    rawSnapshot = response
                    return response
                }
            )
            guard let capability, capability.binding == observedBinding, verifiedConnection() else {
                if diagnosticsStartup.current == enrollment { revokeDiagnostics() }
                return nil
            }
            if diagnosticsCapability != capability {
                diagnosticsCapability = capability
                guard let exchange = diagnosticJobExchange(enableProviderJobs: Self.enableDevProviderDiagnostics,
                    capability: capability, currentCapability: { [weak self] in self?.diagnosticsCapability }) else {
                    revokeDiagnostics()
                    return nil
                }
                diagnosticsSession = VPNDiagnosticsLocalSession.make(capability: capability, snapshot: {
                    guard let reply = try await sendOwned(capability.request(.snapshot)) else {
                        throw CocoaError(.xpcConnectionInterrupted)
                    }
                    let message = try JSONDecoder().decode(VPNDiagnosticsSnapshot.self, from: reply)
                    guard message.version == 1, message.error == nil, let observation = message.result else {
                        throw CocoaError(.coderReadCorrupt)
                    }
                    return observation
                }, exchange: exchange, translate: { $0 })
                // No verified dedicated TX/RX path or exclusive writer arrives from this provider.
                providerLatency = ProviderLatencyWire(verifiedEndpoint: { nil }, exchange: Self.ownedDiagnosticsSender(
                    preserveCancelledPingStartReceipt: true, ownsConnection: verifiedConnection, send: lowerSend
                ))
            }
            return rawSnapshot
        } catch {
            if diagnosticsStartup.current == enrollment { revokeDiagnostics() }
            return nil
        }
    }

    static func ownedDiagnosticsSender(preserveCancelledPingStartReceipt: Bool = false,
                                       ownsConnection: @escaping @MainActor () -> Bool,
                                       send: @escaping VPNDiagnosticsProviderTransport.Exchange)
        -> VPNDiagnosticsProviderTransport.Exchange {
        { request in
            try Task.checkCancellation()
            guard ownsConnection() else { throw TunnelBarrierError.unconfirmed }
            let reply = try await send(request)
            guard ownsConnection() else { throw TunnelBarrierError.unconfirmed }
            if Task.isCancelled {
                // Only the Ping owner can consume a late Start receipt for cleanup.
                guard preserveCancelledPingStartReceipt,
                      let fields = try? JSONSerialization.jsonObject(with: request) as? [String: Any],
                      fields["version"] as? Int == 1, fields["command"] as? String == "start",
                      fields["mode"] as? String == "icmp" else { throw CancellationError() }
            }
            return reply
        }
    }

    func revokeProviderPromptChannel() {
        promptStartup.revoke()
        activePromptChannel?.close()
        activePromptChannel = nil
    }

    func refreshProviderPromptChannel() -> ProviderPromptChannel? {
        guard ProviderPromptChannel.runtimeEnabled,
              let session = manager?.connection as? NETunnelProviderSession else {
            revokeProviderPromptChannel()
            return nil
        }
        guard let proof = promptStartup.admit(verifiedPromptOwner(), configurationID: configurationID,
                                              sessionID: ObjectIdentifier(session), connecting: session.status == .connecting)
        else {
            activePromptChannel?.close()
            activePromptChannel = nil
            return nil
        }
        if let activePromptChannel { return activePromptChannel }
        let startupConfiguration = configurationID
        guard let channel = ProviderPromptChannel.runtime(scope: proof.scope, session: session,
            canPoll: { [weak self, weak session] in
                guard let self, let session else { return false }
                return promptStartup.owns(proof, configurationID: configurationID,
                                          sessionID: ObjectIdentifier(session), connecting: session.status == .connecting)
            }, confirmedOwner: { [weak self, weak session] in
                guard let self, let session, manager?.connection === session,
                      configurationID == startupConfiguration, verifiedPromptOwner() == proof else { return nil }
                return proof
            }) else { return nil }
        activePromptChannel = channel
        return channel
    }

    func diagnosticJobExchange(enableProviderJobs: Bool = false,
                               capability: VPNDiagnosticsProviderTransport.Capability?,
                               currentCapability: @escaping @MainActor () -> VPNDiagnosticsProviderTransport.Capability?)
        -> VPNDiagnosticsProviderTransport.Exchange? {
        guard enableProviderJobs, let capability, let owner = identity,
              let session = manager?.connection as? NETunnelProviderSession else { return nil }
        let generation = statisticsGeneration
        return VPNDiagnosticsProviderTransport.exchange(enableProviderJobs: enableProviderJobs,
            capability: capability, currentCapability: currentCapability,
            ownsConnection: { [weak self, weak session] in
                guard let self, let session else { return false }
                return statisticsGeneration == generation && manager?.connection === session
                    && identity == owner && isConnected(to: owner)
            }, sendProviderMessage: { [weak self, weak session] request in
                guard let self, let session else { throw TunnelBarrierError.unconfirmed }
                return try await send(request, to: session)
            })
    }

    func retryNow(expected: PacketTunnelRetryTarget, isCurrent: () -> Bool,
                  onDispatch: () throws -> Void) async throws {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            throw TunnelBarrierError.unconfirmed
        }
        let generation = statisticsGeneration
        func verify() throws {
            try Task.checkCancellation()
            guard isCurrent(), generation == statisticsGeneration, manager?.connection === session,
                  identity == expected.tunnel, isConnected(to: expected.tunnel),
                  expected.deadline > .now else { throw TunnelBarrierError.unconfirmed }
        }
        try verify()
        let deadline = ContinuousClock.now + .seconds(3)
        let data = try await send(Data(#"{"version":1,"command":"snapshot"}"#.utf8), to: session, until: deadline)
        try TunnelDeadline(end: deadline).check()
        try verify()
        guard let data, let snapshot = try? JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: data),
              snapshot.acceptedResult?.retryTarget(tunnel: expected.tunnel) == expected else {
            throw TunnelBarrierError.unconfirmed
        }
        let request = try expected.request()
        try TunnelDeadline(end: deadline).check()
        try verify()
        try onDispatch()
        let reply = try await send(request, to: session, until: deadline)
        try TunnelDeadline(end: deadline).check()
        try Task.checkCancellation()
        // The accepted retry can advance the engine attempt before the reply arrives.
        guard isCurrent(), generation == statisticsGeneration, manager?.connection === session,
              identity == expected.tunnel, isConnected(to: expected.tunnel),
              PacketTunnelRetryTarget.acceptsReply(reply) else { throw TunnelBarrierError.unconfirmed }
    }

    private func send(_ request: Data, to session: NETunnelProviderSession,
                      until deadline: ContinuousClock.Instant = .now + .seconds(3)) async throws -> Data? {
        try await TunnelProviderMessage.read(until: deadline) { reply in
            try session.sendProviderMessage(request, responseHandler: reply)
        }
    }
}
