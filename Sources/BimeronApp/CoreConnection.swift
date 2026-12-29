import AppKit
import BimeronDaemon
import BimeronModel
import BimeronStatistics
import CryptoKit
import Foundation
import Observation

@MainActor @Observable final class CoreConnection {
    nonisolated static let revision = CoreSource.revision
    private let recoveryFixture: (target: TunnelStopTarget, timeout: Duration, recover: @MainActor (TunnelStopTarget) async throws -> Void)?
    private let packetTunnel: PacketTunnelController?
    let systemTunnel: SystemTunnelActivation?
    var usesPacketTunnel: Bool { packetTunnel != nil }
    private(set) var activeProfileID: UUID?
    private(set) var profileOwnership: VPNProfileOwnership?
    private(set) var identity: TunnelIdentity?
    private(set) var stopTarget: TunnelStopTarget?
    private(set) var confirmedCleanupTarget: TunnelStopTarget?
    private(set) var recoverySnapshot: RecoveryPresentation.Reply?
    private var observedRetryTarget: PacketTunnelRetryTarget?
    private var dispatchedRetryTarget: PacketTunnelRetryTarget?
    private var retryInFlight = false

    var retryTarget: PacketTunnelRetryTarget? {
        guard !busy, !refreshing, !command.pending, !retryInFlight, let target = observedRetryTarget,
              target != dispatchedRetryTarget, target.deadline > .now,
              target.tunnel == identity, state == .connected else { return nil }
        return target
    }

    var canRetryNow: Bool { retryTarget != nil }

    func retryNow(expected: PacketTunnelRetryTarget, onDispatch: () throws -> Void) async throws {
        guard !refreshing, let packetTunnel, retryTarget == expected else { throw TunnelBarrierError.unconfirmed }
        retryInFlight = true
        defer { retryInFlight = false }
        let generation = tunnelGeneration
        try await packetTunnel.retryNow(expected: expected) { [self] in
            !busy && !command.pending && generation == tunnelGeneration && identity == expected.tunnel
        } onDispatch: {
            try onDispatch()
            self.dispatchedRetryTarget = expected
        }
    }
    private static let systemRecovery = "Cannot verify the VPN session. Retry after unlocking your Mac. If needed, remove only the disconnected Bimeron Direct VPN configuration in System Settings."
    private var cleanupReasonKey: String?
    var recoveryReasonKey: String? {
        if command.pending && !busy {
            return "The VPN operation has an unknown outcome. Reopen Bimeron if it does not finish."
        }
        return cleanupReasonKey
    }
    private let command = TunnelCommand()
    private var tunnelGeneration = 0
    private let client: DaemonClient
    private(set) var state: LifecycleState = .unknown
    private(set) var busy = false
    private(set) var refreshing = false
    private(set) var hasReadStatus = false
    var checkingInitialStatus: Bool {
        !hasReadStatus || systemTunnel?.phase == .checking
    }
    private(set) var startRequestRevision = 0
    private(set) var actionError: String?
    private(set) var active = false
    private(set) var profileName: String?
    private let launch: @Sendable () async throws -> Void
    private let pause: @Sendable () async throws -> Void
    private let waitAttempts: Int
    private(set) var launchError: CoreLauncher.Failure?
    private var lastKnownSessionActive = false
    private var observedState: LifecycleState?
    private var sessionObservedThisRun = false
    private(set) var reachable = false
    private(set) var reason: String?
    private(set) var journal: [LogEntry] = []
    private(set) var statistics: ConnectionStatistics?
    private(set) var providerDiagnosticsSession: VPNDiagnosticsSession?
    private(set) var providerLatency: ProviderLatencyWire?
    private(set) var providerPromptChannel: ProviderPromptChannel?

    private var networkInterfaceObservation: NetworkInterfaceSnapshot?

    func confirmedNetworkInterface(for libraryID: UUID) -> String? {
        guard reachable, active, !busy, state == .connected, recoveryReasonKey == nil,
              let ownership = profileOwnership, let identity, ownership.identity == identity,
              packetTunnel?.isConnected(to: identity) == true else { return nil }
        return networkInterfaceObservation?.confirmedName(for: libraryID, ownership: ownership)
    }

    private let menuEndpointLifetime = TrayEndpointLifetime()
    var menuEndpoint: String? {
        guard state == .connected, active, reachable, !busy, recoveryReasonKey == nil,
              let observation = menuEndpointLifetime.current, observation.owner == identity,
              packetTunnel?.isConnected(to: observation.owner) == true else { return nil }
        return observation.address
    }
    private var packetObservations = SessionObservations()
    var statisticsDetails: SessionObservations.Details? {
        state == .connected && statistics?.latest != nil ? packetObservations.details : nil
    }
    func clearJournal() { journal.removeAll() }

    private var lastTunnelDiagnostic: String?
    private func recordTunnelDiagnostic(_ line: String) {
        guard line != lastTunnelDiagnostic else { return }
        lastTunnelDiagnostic = line
        journal.append(LogEntry(message: line, origin: .networkExtension))
        journal = Array(journal.suffix(500))
    }

    private var eventInstance: String?
    private var cursor: UInt64 = 0
    private var statisticsAdapter: DaemonStatisticsAdapter?

    init(client: DaemonClient = DaemonClient(expectedRevision: CoreConnection.revision),
         launch: @escaping @Sendable () async throws -> Void = { try await CoreLauncher.launch() },
         waitAttempts: Int = 20,
         pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) },
         recoveryFixture: (target: TunnelStopTarget, timeout: Duration,
                           recover: @MainActor (TunnelStopTarget) async throws -> Void)? = nil) {
        self.recoveryFixture = recoveryFixture
        stopTarget = recoveryFixture?.target
        let kind = Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String
        systemTunnel = recoveryFixture == nil && kind == "system-extension" ? SystemTunnelActivation(bundle: .main) : nil
        packetTunnel = recoveryFixture == nil && (kind == "app-extension" || systemTunnel != nil)
            ? PacketTunnelController(bundleID: Bundle.main.bundleIdentifier ?? "com.noob-rp.bimeron") : nil
        self.launch = launch
        self.pause = pause
        self.waitAttempts = waitAttempts
        self.client = client
    }

    var profileStatusKey: String {
        switch state {
        case .unknown: isQuietIdle ? "Unavailable" : "Connection status unknown"
        case .stopped: "Not connected"
        case .connected: "Connected"
        case .starting, .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .stopping: "Disconnecting…"
        case .cleanupUnconfirmed: "Cleanup unconfirmed"
        case .failed: isHistoricalTerminal ? "Not connected" : "Connection failed"
        }
    }

    var statusKey: String {
        switch state {
        case .unknown: !usesPacketTunnel && isQuietIdle ? "Not connected" : "Core: unknown or unavailable"
        case .stopped: "Not connected"
        case .connected: "Core: connected"
        case .connecting, .starting: "Core: connecting"
        case .reconnecting: "Core: reconnecting"
        case .stopping: "Core: stopping; cleanup pending"
        case .cleanupUnconfirmed: "Core: error; cleanup unconfirmed"
        case .failed: isHistoricalTerminal ? "Not connected" : "Core: connection failed"
        }
    }

    var isQuietIdle: Bool {
        !lastKnownSessionActive && ([.unknown, .stopped].contains(state) || isHistoricalTerminal)
    }

    private var isHistoricalTerminal: Bool {
        !active && [.stopped, .failed].contains(state) && !sessionObservedThisRun
    }

    var runningStatusKey: String { reachable ? "Core running" : "Core not running" }

    var actionErrorKey: String? { Self.errorKey(actionError: actionError, launchError: launchError) }

    static func errorKey(actionError: String? = nil, launchError: CoreLauncher.Failure? = nil) -> String? {
        if let launchError {
            switch launchError {
            case .cancelled: return "Administrator approval was cancelled. Core was not started."
            case .failed: return "Core could not be installed or launched. Check administrator access and the app bundle."
            case .timeout: return "Core did not become ready in time. Try Start again."
            case .incompatible: return "A different or incompatible Core is running. Stop it explicitly before trying again."
            }
        }
        guard let actionError else { return nil }
        switch actionError {
        case "invalid_configuration": return "Core rejected the configuration. Edit or validate the selected profile before trying again."
        case "ikev2_requires_foreground_user_session": return "IKEv2 is unavailable through daemon Start. Select another protocol."
        case "session_stop_failed", "cleanup_failed": return "Core could not finish stopping the connection. Check the failure reason and connection status."
        case "session_start_failed": return "Core could not start the connection. Check the failure reason before trying again."
        case "session_already_running": return "A connection is already running. Stop it before starting another."
        case "stale_instance", "stale_session": return "The connection changed before the request completed. Check its current status and try again."
        case "daemon_shutting_down": return "Core is shutting down. Wait for it to stop, then try Start again."
        default: return "Core could not complete the request. Check the connection status before trying again."
        }
    }

    var canStart: Bool {
        if let systemTunnel, systemTunnel.phase != .ready { return false }
        guard recoveryReasonKey == nil else { return false }
        if usesPacketTunnel && (!reachable || state == .unknown) { return false }
        return !busy && (state == .unknown || ([.stopped, .failed].contains(state) && !active))
    }
    var canStop: Bool { !busy && active && ![.unknown, .starting, .stopping].contains(state) }

    func monitor(didRefresh: () -> Void = {}) async {
        while !Task.isCancelled {
            await refresh()
            guard !Task.isCancelled else { break }
            didRefresh()
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
        }
        await client.invalidate()
        if !sessionObservedThisRun { observedState = nil }
        state = .unknown
        if packetTunnel != nil { invalidatePacketObservations() }
    }

    func diagnosticsSnapshot() async throws -> Data? {
        guard !busy, !command.pending, let observed = identity, let packetTunnel else { return nil }
        let generation = tunnelGeneration
        let data = try await packetTunnel.statisticsSnapshot()
        guard generation == tunnelGeneration, observed == identity,
              packetTunnel.isConnected(to: observed) else { return nil }
        return data
    }

    func refresh() async {
        guard !busy, !refreshing, !retryInFlight else { return }
        refreshing = true
        defer {
            refreshing = false
            if !Task.isCancelled { hasReadStatus = true }
        }
        if packetTunnel != nil { await refreshPacketTunnel(); return }
        await client.reconcile()
        await update()
        await pollTelemetry()
    }

    private func stopTunnel(_ tunnel: PacketTunnelController, target: TunnelStopTarget,
                            deadline: ContinuousClock.Instant) async throws {
        let owns = !command.pending
        if owns {
            busy = true
            tunnelGeneration += 1
            invalidatePacketObservations()
        }
        defer { if owns { busy = false } }
        let limit = TunnelDeadline(end: deadline)
        do {
            try await command.run(until: deadline, joining: target) {
                if self.active { try await tunnel.stop(expected: target, deadline: limit) }
                try await waitForTunnelCleanup(deadline: limit, observe: {
                    try await tunnel.refresh()
                    try limit.check()
                    self.copyTunnelState(tunnel)
                    guard tunnel.stopTarget == target else { return .unknown }
                    return tunnel.result(for: target.identity)
                }, pause: self.pause)
            }
            actionError = nil
        } catch {
            if owns { observePacketStopFailure() }
            throw error
        }
    }

    func stopForSwitch(expected: TunnelIdentity, deadline: ContinuousClock.Instant) async throws {
        guard let packetTunnel, !busy, identity == expected else { throw TunnelBarrierError.unconfirmed }
        let target = TunnelStopTarget(configurationID: expected.profileID.uuidString, identity: expected)
        try await stopTunnel(packetTunnel, target: target, deadline: deadline)
    }

    func recoverVPN() async throws {
        try await recoverVPN(expected: stopTarget)
    }

    func recoverVPN(expected: TunnelStopTarget?) async throws {
        guard !busy, let stopTarget, stopTarget == expected,
              packetTunnel != nil || recoveryFixture != nil else { throw TunnelBarrierError.unconfirmed }
        busy = true
        tunnelGeneration += 1
        invalidatePacketObservations()
        defer { busy = false }
        let deadline = ContinuousClock.now + (recoveryFixture?.timeout ?? .seconds(15))
        confirmedCleanupTarget = nil
        try await command.run(until: deadline) {
            if let recoveryFixture = self.recoveryFixture {
                try await recoveryFixture.recover(stopTarget)
            } else if let packetTunnel = self.packetTunnel {
                try await packetTunnel.recover(expected: stopTarget, deadline: .init(end: deadline))
            }
        }
        if let packetTunnel { copyTunnelState(packetTunnel) }
        cleanupReasonKey = nil
        actionError = nil
    }

    func start(file: URL, libraryID: UUID, original: Data, prepared: Data,
               predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant? = nil) async throws {
        guard systemTunnel == nil || systemTunnel?.phase == .ready,
              let packetTunnel, !busy, predecessor == nil || deadline != nil else {
            throw TunnelBarrierError.unconfirmed
        }
        startRequestRevision += 1
        busy = true
        tunnelGeneration += 1
        invalidatePacketObservations()
        defer { busy = false }
        let end = deadline ?? .now + .seconds(15)
        do {
            try await command.run(until: end) {
                try await packetTunnel.start(file: file, libraryID: libraryID, original: original,
                                             prepared: prepared, predecessor: predecessor, deadline: .init(end: end))
            }
            actionError = nil
            copyTunnelState(packetTunnel)
            recordTunnelDiagnostic("VPN stage=dispatch outcome=accepted")
        } catch {
            copyTunnelState(packetTunnel)
            recordTunnelDiagnostic(TunnelOperationDiagnostic.failure(stage: packetTunnel.operationStage, error: error))
            actionError = "session_start_failed"
            throw error
        }
    }

    func start(file: URL) async {
        guard canStart else { return }
        startRequestRevision += 1
        launchError = nil
        if usesPacketTunnel {
            do {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                    throw TunnelBarrierError.unconfirmed
                }
                let original = try await Task.detached { try ConfigDocument.readLimited(file) }.value
                try Task.checkCancellation()
                let prepared = try await PacketTunnelController.prepareProfile(at: file, expected: original)
                try Task.checkCancellation()
                try await start(file: file, libraryID: id, original: original, prepared: prepared.data, predecessor: nil)
            } catch { actionError = "session_start_failed"; reason = "VPN configuration could not be saved or started." }
            return
        }
        busy = true
        defer { busy = false }
        await client.reconcile(waitForInFlight: true)
        if await client.incompatible {
            launchError = .incompatible
            await update()
            return
        }
        if await !client.guardsSupported {
            try? await pause()
            await client.reconcile()
            if await client.incompatible {
                launchError = .incompatible
                await update()
                return
            }
        }
        if await !client.guardsSupported {
            do {
                try await launch()
                for _ in 0..<waitAttempts {
                    await client.reconcile()
                    if await client.incompatible { throw CoreLauncher.Failure.incompatible }
                    if await client.guardsSupported { break }
                    try await pause()
                }
                guard await client.guardsSupported else { throw CoreLauncher.Failure.timeout }
            } catch {
                launchError = (error as? CoreLauncher.Failure) ?? .failed
                await update()
                return
            }
        }
        guard [.stopped, .failed].contains(await client.state), await client.guardsSupported else {
            await update()
            return
        }
        let path = file.standardizedFileURL.path
        let id = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        sessionObservedThisRun = true
        await client.connect(DaemonProfile(id: id, configPath: path))
        await update()
    }

    @discardableResult func stop() async -> Bool {
        guard canStop else { return false }
        if usesPacketTunnel { return await stopForQuit(expected: stopTarget) == nil }
        busy = true
        defer { busy = false }
        await client.reconcile(waitForInFlight: true)
        await update()
        // A session may have finished since the last status poll.
        guard reachable, active, ![.unknown, .starting, .stopping].contains(state) else { return false }
        await client.disconnect()
        await update()
        return true
    }

    func refreshForQuit() async {
        if packetTunnel != nil {
            if !busy { await refreshPacketTunnel() }
            return
        }
        await client.reconcile(waitForInFlight: true)
        await update()
    }

    func stopForQuit(timeout: Duration = .seconds(15), expected: TunnelStopTarget? = nil) async -> String? {
        let deadline = ContinuousClock.now + timeout
        if let packetTunnel {
            let failure = "Core could not finish stopping the connection. Check the failure reason and connection status."
            guard let target = expected ?? stopTarget else { return failure }
            do {
                try await stopTunnel(packetTunnel, target: target, deadline: deadline)
                return nil
            } catch { return failure }
        }
        var attemptedStop = false
        while ContinuousClock.now < deadline {
            if canStop, await stop() { attemptedStop = true }
            if attemptedStop {
                if let actionErrorKey { return actionErrorKey }
                if reachable && state == .failed && !active {
                    return "Core could not finish stopping the connection. Check the failure reason and connection status."
                }
            }
            if reachable && state == .stopped && !active { return nil }
            do { try await pause() } catch { break }
            await refreshForQuit()
        }
        return "VPN could not be stopped in time. The app will stay open."
    }

    private func copyTunnelState(_ tunnel: PacketTunnelController) {
        if let diagnostic = tunnel.disconnectDiagnostic { recordTunnelDiagnostic(diagnostic) }
        observePacketCleanup(tunnel.cleanup, state: tunnel.state, active: tunnel.active, reachable: tunnel.reachable,
                             blocker: tunnel.cleanupBlocker, target: tunnel.stopTarget)
        if identity != tunnel.identity { invalidatePacketObservations() }
        if tunnel.state != .connected { networkInterfaceObservation = nil }
        identity = tunnel.identity
        stopTarget = tunnel.stopTarget
        activeProfileID = tunnel.activeProfileID
        let observedOwner = tunnel.identity ?? (tunnel.state == .stopping ? tunnel.stopTarget?.identity : nil)
        profileOwnership = .confirmed(libraryID: activeProfileID, identity: observedOwner,
                                      configurationID: tunnel.configurationID)
        profileName = tunnel.profileName
        if actionError == nil { reason = tunnel.reason }
    }

    func observePacketStopFailure() {
        if cleanupReasonKey == nil {
            cleanupReasonKey = "Core could not finish stopping the connection. Check the failure reason and connection status."
        }
    }

    func observePacketCleanup(_ cleanup: PacketTunnelCleanup?, state: LifecycleState, active: Bool, reachable: Bool,
                              blocker: TunnelCleanupBlocker? = nil, target: TunnelStopTarget? = nil) {
        hasReadStatus = true
        confirmedCleanupTarget = cleanup == .confirmed && !active && reachable && blocker == nil && !busy
            ? target : nil
        self.state = state
        self.active = active
        self.reachable = reachable
        if busy || state == .starting || state == .connecting {
            cleanupReasonKey = nil
            return
        }
        if let blocker {
            cleanupReasonKey = blocker.reasonKey
            return
        }
        if systemTunnel != nil, !active, let cleanup, cleanup != .confirmed {
            cleanupReasonKey = Self.systemRecovery
            return
        }
        switch cleanup {
        case .unknown:
            cleanupReasonKey = "VPN cleanup could not be confirmed."
        case .failed(let reason):
            cleanupReasonKey = !active && (reason == "terminal" || reason == "unknown_handle")
                ? nil
                : "Core could not finish stopping the connection. Check the failure reason and connection status."
        case .confirmed, nil: cleanupReasonKey = nil
        case .pending:
            if !busy { cleanupReasonKey = active ? nil : "Core: stopping; cleanup pending" }
        }
    }

    private func refreshPacketTunnel() async {
        guard let packetTunnel, !command.pending else { return }
        confirmedCleanupTarget = nil
        tunnelGeneration += 1
        let generation = tunnelGeneration
        do {
            try await packetTunnel.refresh()
            guard !Task.isCancelled, generation == tunnelGeneration else { return }
            copyTunnelState(packetTunnel)
            lastKnownSessionActive = active
            if active { sessionObservedThisRun = true }
            providerPromptChannel = packetTunnel.refreshProviderPromptChannel()
            let observed = identity
            let data = try? await packetTunnel.statisticsSnapshot()
            guard !Task.isCancelled, generation == tunnelGeneration else { return }
            let envelope = data.flatMap { try? JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: $0) }
            let connectedOwner = observed.flatMap {
                packetTunnel.isConnected(to: $0) && $0 == identity ? $0 : nil
            }
            let current = connectedOwner == nil ? nil : envelope?.acceptedResult
            if let owner = observed, let address = current?.menuEndpoint {
                menuEndpointLifetime.replace(owner: owner, address: address)
            } else {
                menuEndpointLifetime.clear()
            }
            recoverySnapshot = current?.recovery
            observedRetryTarget = observed.flatMap { current?.retryTarget(tunnel: $0) }
            let counters = current?.snapshot.counters
            _ = packetObservations.observe(identity: current?.identity, counters: counters?.traffic,
                                           details: counters?.details, endpoint: nil, at: packetOrigin.duration(to: .now))
            statistics = packetObservations.statistics
            let ownedSnapshot = await packetTunnel.refreshProviderDiagnostics(publicResult: current)
            guard !Task.isCancelled, generation == tunnelGeneration else { return }
            providerDiagnosticsSession = packetTunnel.diagnosticsSession
            providerLatency = packetTunnel.providerLatency
            let evidence = ownedSnapshot.flatMap { try? JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: $0) }
            networkInterfaceObservation = connectedOwner.flatMap {
                evidence?.confirmedNetworkInterface(observedOwner: $0, connectedOwner: $0)
            }
            if observedState != state {
                journal.append(LogEntry(message: "NetworkExtension: \(state)", origin: .networkExtension))
                journal = Array(journal.suffix(500))
                observedState = state
            }
        } catch {
            guard !Task.isCancelled, generation == tunnelGeneration else { return }
            recordTunnelDiagnostic(TunnelOperationDiagnostic.failure(stage: packetTunnel.operationStage, error: error))
            packetTunnel.revokeProviderPromptChannel()
            invalidatePacketObservations()
            // A missing provider reply is a telemetry failure, not evidence that NE stopped.
            if !packetTunnel.reachable && !busy {
                identity = nil
                stopTarget = nil
                activeProfileID = nil
                profileOwnership = nil
                reachable = false
                if systemTunnel?.phase == .ready {
                    cleanupReasonKey = Self.systemRecovery
                }
                state = .unknown
            }
        }
    }

    private func invalidatePacketObservations() {
        providerDiagnosticsSession = nil
        providerLatency = nil
        providerPromptChannel = nil
        networkInterfaceObservation = nil
        menuEndpointLifetime.clear()
        recoverySnapshot = nil
        observedRetryTarget = nil
        _ = packetObservations.observe(identity: nil, counters: nil, details: nil, endpoint: nil,
                                       at: packetOrigin.duration(to: .now))
        statistics = packetObservations.statistics
    }

    private let packetOrigin = ContinuousClock.now

    private func update() async {
        let error = await client.actionError
        let supported = await client.guardsSupported
        let observed = await client.state
        let incompatible = await client.incompatible
        let currentReason = await client.reason
        let session = await client.session
        guard !Task.isCancelled else { return }
        actionError = error
        reachable = supported && !incompatible
        state = reachable ? observed : .unknown
        if reachable || (launchError == .incompatible && !incompatible) { launchError = nil }
        reason = currentReason
        active = session?.active == true
        if reachable {
            if active || [.starting, .connecting, .connected, .reconnecting, .stopping].contains(state) {
                sessionObservedThisRun = true
                lastKnownSessionActive = true
            } else if [.stopped, .failed].contains(state) {
                lastKnownSessionActive = false
            }
            // An initial inactive terminal snapshot is daemon history, not a new failure.
            if state == .failed, let observedState, observedState != .failed {
                sessionObservedThisRun = true
            }
            observedState = state
        } else if !sessionObservedThisRun {
            observedState = nil
        }
        if isHistoricalTerminal { reason = nil }
        profileName = session?.profile_name
    }

    private func pollTelemetry() async {
        guard reachable, let instance = await client.instance else {
            await statisticsAdapter?.invalidate()
            statistics = nil
            return
        }
        if eventInstance != instance { eventInstance = instance; cursor = 0 }
        do {
            let response = try await client.read(DaemonRequest(command: "events", after: cursor))
            guard response.instance == instance, response.error == nil else { return }
            if let next = response.cursor, next >= cursor {
                let events = response.events ?? []
                guard events.allSatisfy({ $0.sequence > cursor && $0.sequence <= next }),
                      zip(events, events.dropFirst()).allSatisfy({ $0.sequence < $1.sequence }) else { return }
                if response.dropped == true { journal.append(LogEntry(message: "Core event history gap", origin: .core)) }
                let receivedAt = Date.now
                journal.append(contentsOf: events.map { LogEntry(coreEvent: $0.event, receivedAt: receivedAt) })
                journal = Array(journal.suffix(500))
                cursor = next
            }
        } catch { /* The next reconciliation determines reachability. */ }
        guard active, let session = await client.session else {
            await statisticsAdapter?.invalidate()
            statistics = nil
            return
        }
        if statisticsAdapter == nil {
            let client = client
            statisticsAdapter = DaemonStatisticsAdapter(
                statistics: ConnectionStatistics(staleAfter: .seconds(10), historyLimit: 60, eventLimit: 0),
                transport: { request in
                    let response = try await client.read(request)
                    // The client already decoded and authenticated the framed response.
                    return try JSONEncoder().encode(response) + Data([10])
                })
        }
        guard let adapter = statisticsAdapter else { return }
        let identity = ConnectionStatistics.Identity(instance: instance, session: session.id)
        if await adapter.statistics.token?.identity != identity { await adapter.confirm(identity) }
        await adapter.poll()
        statistics = await adapter.statistics
    }
}


@MainActor @Observable final class TrayEndpointLifetime {
    private let wait: (ContinuousClock.Instant) async throws -> Void
    private var observation: (owner: TunnelIdentity, address: String, expires: ContinuousClock.Instant)?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    init(wait: @escaping (ContinuousClock.Instant) async throws -> Void = { try await ContinuousClock().sleep(until: $0) }) {
        self.wait = wait
    }

    var current: (owner: TunnelIdentity, address: String)? {
        guard let observation, .now < observation.expires else { return nil }
        return (observation.owner, observation.address)
    }

    @discardableResult
    func replace(owner: TunnelIdentity, address: String, at now: ContinuousClock.Instant = .now) -> Task<Void, Never> {
        clear()
        let expires = now + .seconds(10)
        observation = (owner, address, expires)
        let expected = generation
        let task = Task { [weak self, wait] in
            do { try await wait(expires) } catch { return }
            guard let self, generation == expected else { return }
            clear()
        }
        timer = task
        return task
    }

    func clear() {
        generation = UUID()
        timer?.cancel()
        timer = nil
        observation = nil
    }
}
