import BimeronCoreCLI
import BimeronModel
import Foundation
import Observation

@MainActor @Observable final class AppModel {
    let subscriptionController = SubscriptionController()
    var requestedSubscriptionID: UUID?
    let connection: CoreConnection
    private let vpn: any VPNCommands
    let launchCoordinator: LaunchCoordinator
    let loginStatus: (() -> LoginRegistration)?
    let notificationStatus: (() async -> Bool)?
    let deliverNotice: ((VPNNotice) async -> Bool)?
    var pendingNotificationPage: Page?
    let applyLoginRegistration: ((Bool) async -> LoginRegistration)?
    let authorizeNotifications: (() async -> Bool)?
    private let launchReadiness: (() -> (tunnel: LaunchPolicy.Tunnel, online: Bool, awake: Bool))?
    var launchPreferences: LaunchPreferences {
        didSet {
            if oldValue.autoConnect != launchPreferences.autoConnect || oldValue.profileID != launchPreferences.profileID {
                launchCoordinator.beforeManualCommand()
            }
            defaults.set(try? JSONEncoder().encode(launchPreferences), forKey: "launchPreferences")
        }
    }

    var autoConnectProfiles: [StoredProfile] {
        profiles.filter { profile in
            let document = profile.document
            guard document.accessProtocol != nil, !document.hasSection("IKEv2"), !document.hasSection("Xray") else {
                return false
            }
            return !vpn.usesPacketTunnel || (document.mode == "vpn"
                && document.value("Interface", "KillSwitch")?.lowercased() != "true")
        }
    }

    func refreshAutoConnect() {
        guard let readiness = launchReadiness?() else { return }
        observeAutoConnect(tunnel: readiness.tunnel, online: readiness.online, awake: readiness.awake)
    }

    func observeAutoConnect(tunnel: LaunchPolicy.Tunnel, online: Bool, awake: Bool) {
        let eligible = libraryAvailable ? Set(autoConnectProfiles.map(\.id)) : nil
        launchCoordinator.observeLaunch(tunnel: tunnel, eligible: eligible, online: online, awake: awake,
                                        canConnectWithoutSwitching: { id in
            if case .connect(_, nil) = self.action(for: id) { return true }
            return false
        }, connect: { id in
            guard case let .connect(profile, nil) = self.action(for: id) else { return }
            self.dispatchVPNAction(.connect(profile, nil), automatic: true)
        })
    }

    var quitting = false
    private var commandErrorRevision = 0
    private var alertRevision = 0
    private(set) var commandErrorKey: String? { didSet { commandErrorRevision += 1 } }
    private var recoveryFailure: (target: TunnelStopTarget, commandRevision: Int?, alertRevision: Int?)?
    private(set) var switching = false
    private var waitingForStop = false
    private var automaticStartPending = false
    var canCancelPendingConnection: Bool { switching || automaticStartPending }
    private var monitoring: Task<Void, Never>?

    func beginObserving() {
        guard monitoring == nil else { return }
        monitoring = Task { [weak self, connection] in
            await connection.monitor {
                self?.reconcileRecoveryFailure()
                self?.refreshAutoConnect()
                self?.refreshRecovery()
            }
        }
        refreshSystemLaunchStatus()

        Task { await load() }
        if let store = try? xrayStore() { subscriptionController.start(store: store) }
    }

    func refreshSystemLaunchStatus() {
        if let loginStatus { launchCoordinator.services.readLogin(loginStatus) }
        if let notificationStatus {
            Task {
                await launchCoordinator.services.readNotifications(launchPreferences.notifications, status: notificationStatus)
            }
        }
    }

    private var recoveryOwner: CoreAttempt?

    private func refreshRecovery() {
        let terminalEvent: VPNNotice? = if connection.reachable, !connection.active {
            switch connection.state {
            case .stopped: .disconnected
            case .failed: .failed
            default: nil
            }
        } else { nil }
        refreshRecovery(connection.recoverySnapshot, terminalEvent: terminalEvent)
    }

    func refreshRecovery(_ reply: RecoveryPresentation.Reply?, terminalEvent: VPNNotice?) {
        guard vpnCommand == nil else { return }
        if let reply {
            let owner = reply.identity
            recoveryOwner = owner
            launchCoordinator.bind(owner)
            launchCoordinator.recovery.update(reply, now: Date(), supportsRetry: connection.canRetryNow)
            let event: VPNNotice? = switch reply.status.State {
            case "connected": .connected
            case "reconnecting": .recovering
            case "failed": .failed
            default: nil
            }
            if let event { postNotice(event, owner: owner) }
        } else if let terminalEvent {
            let owner = recoveryOwner
            recoveryOwner = nil
            launchCoordinator.bind(nil)
            if let owner { postNotice(terminalEvent, owner: owner, endingSession: true) }
        } else {
            launchCoordinator.recovery.bind(nil)
        }
    }

    private func postNotice(_ event: VPNNotice, owner: CoreAttempt, endingSession: Bool = false) {
        guard let deliverNotice else { return }
        Task {
            await launchCoordinator.services.post(event, attempt: owner, endingSession: endingSession, deliver: deliverNotice)
        }
    }

    func endObserving() {
        monitoring?.cancel()
        monitoring = nil
        subscriptionController.stop()
    }

    private let now: () -> ContinuousClock.Instant
    var recoveryReasonKey: String? { vpn.recoveryReasonKey }
    var profilesStatusKey: String {
        if recoveryReasonKey != nil { return "VPN recovery required" }
        if connection.state == .unknown && connection.checkingInitialStatus { return "Checking VPN status…" }
        return connection.profileStatusKey
    }
    var canRecover: Bool { recoveryReasonKey != nil && vpn.stopTarget?.identity != nil && vpnCommand == nil && !quitting && !presentingSheet && alertMessage == nil }
    private(set) var vpnCommand: Task<Void, Never>?
    private var vpnCommandID: UUID?
    var page: Page = .profiles
    enum LibraryState: Equatable { case loading, ready, partial(Int), failed }
    private(set) var libraryState: LibraryState = .loading
    @ObservationIgnored private var localXrayStore: LocalXrayStore?

    func xrayStore() throws -> LocalXrayStore {
        if let localXrayStore { return localXrayStore }
        let directory = ProfileLibrary.defaultDirectory().deletingLastPathComponent().appending(path: "Xray")
        let store = try LocalXrayStore(directory: directory)
        localXrayStore = store
        return store
    }

    var showAdd = false
    var editingProfile = false
    var presentingXray = false
    var presentingSheet: Bool { showAdd || editingProfile || presentingXray || showDeleteDialog || showDiagnostics }
    private var loadGeneration = 0
    var profiles: [StoredProfile] = []
    var selectedID: UUID?
    var showDiagnostics = false
    var showDeleteDialog = false
    private var deletedProfiles: [(profile: StoredProfile, created: Date)] = []
    private var restoredProfiles: [(profile: StoredProfile, created: Date)] = []
    private(set) var historyBusy = false
    private(set) var orderBusy = false
    var alertMessage: String? { didSet { alertRevision += 1 } }
    var alertTitle: String {
        switch alertMessage {
        case t("VPN recovery verified."): t("VPN Recovery")
        case t("Profile added, but its list order could not be saved"): t("Warning")
        default: t("Error")
        }
    }
    private var diagnosticHistory = DiagnosticHistory()
    var log: [LogEntry] { LogEntry.merging(core: connection.journal, local: diagnosticHistory.entries) }
    var keepPreviousLogEntries: Bool { didSet { defaults.set(keepPreviousLogEntries, forKey: "keepPreviousLogEntries") } }
    var language: String { didSet { defaults.set(language, forKey: "language") } }
    private(set) var pendingLanguage: String?

    func proposeLanguage(_ candidate: String) {
        guard ["en", "ru"].contains(candidate), candidate != language else { return }
        pendingLanguage = candidate
    }

    func resolveLanguageChange(apply: Bool) {
        if apply, let pendingLanguage { language = pendingLanguage }
        pendingLanguage = nil
    }
    private let applyTheme: (AppTheme) -> Void
    var theme: AppTheme {
        didSet {
            defaults.set(theme.rawValue, forKey: "theme")
            applyTheme(theme)
        }
    }
    private let defaults: UserDefaults
    let library: ProfileLibrary
    private let coreCLI: CoreCLI?
    private(set) var coreSelection: SessionCoreSelection = .defaultResolver
    private(set) var validationBusy = false
    private var coreProbe: Task<Void, Never>?
    private var coreProbeGeneration = UUID()

    var coreSelectionStatus: String { t(coreSelection.statusKey) }
    var validationCLI: CoreCLI? {
        switch coreSelection {
        case .defaultResolver: coreCLI
        case .compatible(let cli): cli
        case .probing, .blocked: nil
        }
    }

    /// Calling this method confirms consent to execute this candidate for metadata and validation.
    func selectCoreExecutable(_ url: URL, timeout: Duration = .seconds(10)) {
        guard !validationBusy else { return }
        coreProbe?.cancel()
        let generation = UUID()
        coreProbeGeneration = generation
        coreSelection = .probing
        let cli = CoreCLI(executableURL: url, timeout: timeout, outputLimit: 65_536)
        coreProbe = Task { [weak self] in
            do {
                try await SessionCoreSelection.probe(cli)
                guard let self, self.coreProbeGeneration == generation, !Task.isCancelled else { return }
                self.coreSelection = .compatible(cli)
                self.coreProbe = nil
            } catch {
                guard let self, self.coreProbeGeneration == generation else { return }
                self.coreSelection = .blocked
                self.coreProbe = nil
            }
        }
    }

    func cancelCoreProbe() {
        guard !validationBusy else { return }
        coreProbeGeneration = UUID()
        coreProbe?.cancel()
        coreProbe = nil
        coreSelection = .blocked
    }

    func resetCoreExecutable() {
        guard !validationBusy else { return }
        cancelCoreProbe()
        coreSelection = .defaultResolver
    }

    func waitForCoreProbe() async { await coreProbe?.value }

    var libraryAvailable: Bool { libraryState != .failed && libraryState != .loading }
    var canAdd: Bool { libraryAvailable && !presentingSheet && alertMessage == nil && !quitting }
    var selected: StoredProfile? { libraryAvailable ? profiles.first { $0.id == selectedID } : nil }
    var canUndoDelete: Bool { libraryAvailable && !deletedProfiles.isEmpty && !historyBusy }
    var canRedoDelete: Bool { libraryAvailable && !restoredProfiles.isEmpty && !historyBusy }

    init(library: ProfileLibrary = ProfileLibrary(directory: ProfileLibrary.defaultDirectory()),
         coreCLI: CoreCLI? = AppModel.defaultCoreCLI(),
         defaults: UserDefaults = .standard,
         preferredLanguages: [String] = Locale.preferredLanguages,
         connection: CoreConnection = CoreConnection(), vpn: (any VPNCommands)? = nil,
         launchReadiness: (() -> (tunnel: LaunchPolicy.Tunnel, online: Bool, awake: Bool))? = nil,
         loginStatus: (() -> LoginRegistration)? = nil,
         notificationStatus: (() async -> Bool)? = nil,
         deliverNotice: ((VPNNotice) async -> Bool)? = nil,
         applyLoginRegistration: ((Bool) async -> LoginRegistration)? = nil,
         authorizeNotifications: (() async -> Bool)? = nil,
         applyTheme: @escaping (AppTheme) -> Void = { _ in },
         xrayStore: LocalXrayStore? = nil,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        self.localXrayStore = xrayStore
        self.vpn = vpn ?? connection
        self.connection = connection
        self.library = library
        self.coreCLI = coreCLI
        self.defaults = defaults
        self.launchReadiness = launchReadiness
        self.loginStatus = loginStatus
        self.notificationStatus = notificationStatus
        self.deliverNotice = deliverNotice
        self.applyLoginRegistration = applyLoginRegistration
        self.authorizeNotifications = authorizeNotifications
        let preferences = defaults.data(forKey: "launchPreferences").flatMap {
            try? JSONDecoder().decode(LaunchPreferences.self, from: $0)
        } ?? LaunchPreferences()
        launchPreferences = preferences
        launchCoordinator = LaunchCoordinator(preferences: preferences)
        keepPreviousLogEntries = defaults.object(forKey: "keepPreviousLogEntries") as? Bool ?? true
        let saved = defaults.string(forKey: "language")
        let systemLanguage = preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        if let saved, ["en", "ru"].contains(saved) {
            language = saved
        } else {
            language = systemLanguage == "ru" ? "ru" : "en"
        }
        self.applyTheme = applyTheme
        theme = defaults.string(forKey: "theme").flatMap(AppTheme.init(rawValue:)) ?? .system
        applyTheme(theme)
    }

    var selectedProfileStartErrorKey: String? {
        profiles.first(where: { $0.id == selectedID })?.document.hasSection("IKEv2") == true
            ? "IKEv2 is unavailable through daemon Start. Select another protocol." : nil
    }

    enum VPNAction: Equatable {
        case connect(StoredProfile, TunnelIdentity?)
        case disconnect(TunnelStopTarget?)
        case cancelSwitch(UUID)
    }

    private var requestedMenuProfileID: UUID?

    var menuTargetProfileID: UUID? {
        if let requestedMenuProfileID { return requestedMenuProfileID }
        guard vpn.usesPacketTunnel, vpn.active, vpn.reachable, menuCurrentProfileID == nil,
              vpn.state == .starting || vpn.state == .connecting else { return nil }
        return activeID
    }

    var menuCurrentProfileID: UUID? {
        guard vpn.active, vpn.reachable, let profile = activeID else { return nil }
        guard vpn.usesPacketTunnel else { return profile }
        guard vpn.state != .starting, vpn.state != .connecting else { return nil }
        let identity = vpn.identity ?? (vpn.state == .stopping ? vpn.stopTarget?.identity : nil)
        guard let ownership = vpn.profileOwnership, let identity,
              ownership.libraryID == profile, ownership.identity == identity else { return nil }
        return profile
    }

    var menuTransitionKey: String? {
        if switching { return "Switching VPN profile…" }
        if waitingForStop { return "Core: stopping; cleanup pending" }
        if menuTargetProfileID != nil { return "Core: connecting" }
        if readingVPNStatus || (connection.state == .unknown && connection.checkingInitialStatus) {
            return "Checking VPN status…"
        }
        return nil
    }

    var menuBarStatusLabel: String {
        if let menuTransitionKey { return t(menuTransitionKey) }
        if MenuBarConnectionSummary.isRecovering(connection.state, facts: launchCoordinator.recovery.facts) {
            return t("Core: reconnecting")
        }
        if connection.state == .unknown { return t("Core: unknown or unavailable") }
        return t(connection.statusKey)
    }

    var menuBarBadge: MenuBarStatusIcon.Badge {
        guard menuTransitionKey == nil else { return .none }
        switch connection.state {
        case .connected:
            guard connection.active, connection.reachable,
                  !vpn.usesPacketTunnel || (vpn.state == .connected && menuCurrentProfileID != nil),
                  recoveryReasonKey == nil,
                  !MenuBarConnectionSummary.isRecovering(connection.state, facts: launchCoordinator.recovery.facts)
            else { return .none }
            return .connected
        case .cleanupUnconfirmed:
            return .failed
        case .failed:
            return connection.statusKey == "Core: connection failed" ? .failed : .none
        default:
            return .none
        }
    }

    var menuBarEndpoint: String? {
        guard menuTransitionKey == nil, MenuBarConnectionSummary.isRecovering(
            connection.state, facts: launchCoordinator.recovery.facts
        ) == false else { return nil }
        return connection.menuEndpoint
    }

    var menuBarTooltip: String {
        let title = "Bimeron — " + menuBarStatusLabel
        return menuBarEndpoint.map { title + " · " + $0 } ?? title
    }

    var activeID: UUID? { vpn.activeProfileID }
    enum SettingsVPNStatus: String {
        case connected = "VPN active"
        case connecting = "VPN connecting"
        case reconnecting = "VPN reconnecting"
        case stopping = "VPN stopping"
    }

    var settingsVPNStatus: SettingsVPNStatus? {
        guard vpn.usesPacketTunnel, vpn.reachable else { return nil }
        switch vpn.state {
        case .connected:
            return vpn.active && vpn.identity != nil && vpn.recoveryReasonKey == nil ? .connected : nil
        case .starting, .connecting:
            return .connecting
        case .reconnecting:
            return .reconnecting
        case .stopping:
            return .stopping
        default:
            return nil
        }
    }

    func action(for id: UUID?) -> VPNAction? {
        guard !quitting, !presentingSheet, alertMessage == nil else { return nil }
        if vpnCommand != nil {
            guard canCancelPendingConnection, id == nil || (switching && id == activeID),
                  let vpnCommandID else { return nil }
            return .cancelSwitch(vpnCommandID)
        }
        if vpn.active, id == nil || (libraryAvailable && id == activeID) {
            return vpn.canStop && (!vpn.usesPacketTunnel || vpn.stopTarget != nil) ? .disconnect(vpn.stopTarget) : nil
        }
        guard libraryAvailable, !historyBusy, !orderBusy,
              let profile = profiles.first(where: { $0.id == id }),
              !profile.document.hasSection("IKEv2") else { return nil }
        if vpn.usesPacketTunnel {
            guard vpn.reachable, profile.document.mode == "vpn",
                  profile.document.value("Interface", "KillSwitch")?.lowercased() != "true" else { return nil }
        }
        if vpn.active {
            guard vpn.usesPacketTunnel, vpn.canStop, activeID != nil, let identity = vpn.identity else { return nil }
            return .connect(profile, identity)
        }
        return vpn.canStart ? .connect(profile, nil) : nil
    }

    private var readingVPNStatus = false

    var showsVPNStatusRetry: Bool {
        connection.state == .unknown && !connection.checkingInitialStatus &&
            (connection.systemTunnel == nil || connection.systemTunnel?.phase == .ready)
    }

    var canRefreshVPNStatus: Bool {
        showsVPNStatusRetry && !connection.refreshing && vpnCommand == nil && !quitting && !readingVPNStatus
    }

    func refreshVPNStatus() async {
        guard canRefreshVPNStatus else { return }
        readingVPNStatus = true
        defer { readingVPNStatus = false }
        await connection.refresh()
    }

    private(set) var retryTask: Task<Void, Never>?

    struct DisplayedRetry: Equatable {
        let target: PacketTunnelRetryTarget
        let action: RecoveryPresentation.RetryAction
    }

    var retryTarget: DisplayedRetry? {
        guard retryTask == nil, vpnCommand == nil, !quitting, !presentingSheet, alertMessage == nil,
              let target = vpn.retryTarget, let action = launchCoordinator.recovery.retryAction,
              action.identity == target.core, action.nextAttemptAt == target.nextAttemptAt,
              action.deadline == target.deadline else { return nil }
        return DisplayedRetry(target: target, action: action)
    }

    func retryNowCommand() -> (() -> Void)? {
        guard let displayed = retryTarget else { return nil }
        return { self.retryNow(displayed: displayed) }
    }

    func retryNow(displayed: DisplayedRetry) {
        guard retryTarget == displayed else { return }
        retryTask = Task {
            defer { retryTask = nil }
            guard !Task.isCancelled, !quitting, !presentingSheet, alertMessage == nil,
                  vpnCommand == nil else { return }
            guard vpn.retryTarget == displayed.target,
                  launchCoordinator.recovery.retryAction == displayed.action else { return }
            commandErrorKey = nil
            do {
                try await vpn.retryNow(expected: displayed.target) {
                    var dispatched = false
                    self.launchCoordinator.recovery.retryNow(
                        displayed.action, at: .now, available: !self.quitting && !Task.isCancelled
                            && !self.presentingSheet && self.alertMessage == nil && self.vpnCommand == nil
                    ) { _ in dispatched = true }
                    guard dispatched else { throw TunnelBarrierError.unconfirmed }
                }
            } catch {
                if !Task.isCancelled { commandErrorKey = "The connection changed before the request completed. Check its current status and try again." }
            }
        }
    }

    func cancelRetry() {
        retryTask?.cancel()
    }

    func performVPNAction(for id: UUID?, displayed: VPNAction?) {
        guard let displayed, displayed == action(for: id) else { return }
        performVPNAction(for: id)
    }

    func performVPNAction(for id: UUID?) {
        launchCoordinator.beforeManualCommand()
        if id == nil {
            retryTask?.cancel()
            launchCoordinator.beforeStop()
        }
        guard let action = action(for: id) else { return }
        if case .cancelSwitch = action {
            cancelDestination()
            return
        }
        if case .disconnect = action {
            retryTask?.cancel()
            launchCoordinator.beforeStop()
        }
        dispatchVPNAction(action, automatic: false)
    }

    private func dispatchVPNAction(_ action: VPNAction, automatic: Bool) {
        automaticStartPending = automatic
        let priorStartRequestRevision = connection.startRequestRevision
        commandErrorKey = nil
        let deadline = now() + .seconds(15)
        if case .connect(let profile, let predecessor) = action {
            requestedMenuProfileID = profile.id
            switching = predecessor != nil
        }
        if case .disconnect = action { waitingForStop = true }
        vpnCommandID = UUID()
        vpnCommand = Task {
            defer {
                vpnCommand = nil
                vpnCommandID = nil
                requestedMenuProfileID = nil
                switching = false
                waitingForStop = false
                automaticStartPending = false
            }
            guard !Task.isCancelled else { return }
            switch action {
            case .cancelSwitch: return
            case .disconnect(let expected):
                let error = await stopVPN(expected: expected, deadline: deadline)
                if !Task.isCancelled { commandErrorKey = error }
            case .connect(let profile, let predecessor):
                do {
                    try await connect(profile, after: predecessor, deadline: deadline)
                } catch is CancellationError {
                    return
                } catch GeoTunnelAdmission.unverifiedReceiver {
                    if !Task.isCancelled {
                        commandErrorKey = "GeoData rules require database access by the tunnel extension."
                    }
                } catch GeoTunnelAdmission.ambiguousMatchers {
                    if !Task.isCancelled {
                        commandErrorKey = "Unsupported routing rules require Raw editing"
                    }
                } catch {
                    if !Task.isCancelled {
                        let currentError = connection.startRequestRevision != priorStartRequestRevision
                            ? connection.actionErrorKey : nil
                        commandErrorKey = recoveryReasonKey ?? currentError ?? "Cannot connect. Check the profile and VPN status."
                    }
                }
            }
        }
    }

    func stopVPN(expected: TunnelStopTarget?, deadline: ContinuousClock.Instant) async -> String? {
        let failure = "Core could not finish stopping the connection. Check the failure reason and connection status."
        let remaining = now().duration(to: deadline)
        guard remaining > .zero, !Task.isCancelled, vpn.active, vpn.stopTarget == expected,
              !vpn.usesPacketTunnel || expected != nil else { return failure }
        waitingForStop = true
        defer { waitingForStop = false }
        let error = await vpn.stopForQuit(timeout: remaining, expected: expected)
        if let error { return error }
        guard !Task.isCancelled, now() < deadline, vpn.reachable, !vpn.active,
              vpn.stopTarget == nil || vpn.stopTarget == expected else { return failure }
        return nil
    }

    nonisolated private static func validateDaemonProfile(_ profile: StoredProfile, file: URL) async throws {
        try Task.checkCancellation()
        guard try ConfigDocument.readLimited(file) == Data(profile.document.text.utf8) else {
            throw EditorSaveError.staleOriginal
        }
        try profile.document.validateLocally()
    }

    private func connect(_ profile: StoredProfile, after predecessor: TunnelIdentity?, deadline: ContinuousClock.Instant) async throws {
        let file = await library.file(for: profile.id)
        try Task.checkCancellation()
        guard profiles.contains(profile), libraryState != .failed, libraryState != .loading else {
            throw EditorSaveError.staleOriginal
        }
        if !vpn.usesPacketTunnel {
            try await Self.validateDaemonProfile(profile, file: file)
            try Task.checkCancellation()
            guard !vpn.active, libraryAvailable, profiles.contains(profile), !quitting,
                  !presentingSheet, alertMessage == nil else { throw EditorSaveError.staleOriginal }
            if !keepPreviousLogEntries { clearLog() }
            await connection.start(file: file)
            return
        }
        try GeoTunnelAdmission.requireVerifiedAccess(for: profile.document)
        let limit = TunnelDeadline(end: predecessor == nil ? nil : deadline)
        if profile.document.isWireGuard {
            guard let context = try await wireGuardContext(for: profile) else { throw WGFailure.unsupported }
            _ = try context.document.validated(for: context.backend)
        }
        let target = try await VPNTarget(profile: profile, file: file, deadline: limit)
        try Task.checkCancellation()
        guard libraryAvailable, profiles.contains(profile), !quitting, !presentingSheet,
              alertMessage == nil else { throw EditorSaveError.staleOriginal }
        if let predecessor {
            guard now() < deadline, vpn.active, vpn.identity == predecessor, vpn.canStop else { throw EditorSaveError.staleOriginal }
            waitingForStop = true
            do {
                defer { waitingForStop = false }
                try await vpn.stopForSwitch(expected: predecessor, deadline: deadline)
            }
            guard switching, !quitting else { return }
            try Task.checkCancellation()
            guard now() < deadline else { throw CocoaError(.userCancelled) }
            try await target.revalidate(deadline: limit)
        }
        guard vpn.reachable, !vpn.active, vpn.canStart, !quitting, !presentingSheet, alertMessage == nil,
              libraryState != .failed, libraryState != .loading, profiles.contains(profile) else {
            throw EditorSaveError.staleOriginal
        }
        try Task.checkCancellation()
        guard predecessor == nil || now() < deadline else { throw CocoaError(.userCancelled) }
        if !keepPreviousLogEntries { clearLog() }
        try await vpn.start(file: file, libraryID: profile.id, original: target.original,
                            prepared: target.prepared, predecessor: predecessor, deadline: predecessor == nil ? nil : deadline)
    }

    func recoverVPN(expected: TunnelStopTarget? = nil) {
        guard canRecover else { return }
        commandErrorKey = nil
        recoveryFailure = nil
        let target = expected ?? vpn.stopTarget
        let pendingCommandRevision = commandErrorRevision
        let pendingAlertRevision = alertRevision
        vpnCommand = Task {
            defer { vpnCommand = nil }
            do {
                try Task.checkCancellation()
                if let expected {
                    try await connection.recoverVPN(expected: expected)
                    if alertRevision == pendingAlertRevision { alertMessage = t("VPN recovery verified.") }
                } else {
                    try await vpn.recoverVPN()
                }
            } catch {
                if !Task.isCancelled {
                    var ownedCommandRevision: Int?
                    var ownedAlertRevision: Int?
                    if commandErrorRevision == pendingCommandRevision {
                        commandErrorKey = "Waiting for VPN cleanup confirmation. Check the tunnel status before retrying."
                        ownedCommandRevision = commandErrorRevision
                    }
                    if expected != nil, alertRevision == pendingAlertRevision {
                        alertMessage = t("Waiting for VPN cleanup confirmation. Check the tunnel status before retrying.")
                        ownedAlertRevision = alertRevision
                    }
                    if let target {
                        recoveryFailure = (target, ownedCommandRevision, ownedAlertRevision)
                    }
                }
            }
        }
    }

    func reconcileRecoveryFailure() {
        guard let failure = recoveryFailure, vpnCommand == nil,
              connection.confirmedCleanupTarget == failure.target,
              !vpn.active, vpn.reachable, recoveryReasonKey == nil else { return }
        if commandErrorRevision == failure.commandRevision { commandErrorKey = nil }
        if alertRevision == failure.alertRevision { alertMessage = nil }
        recoveryFailure = nil
    }

    private func cancelDestination() {
        // The Stop already in progress must finish against its original owner.
        switching = false
        requestedMenuProfileID = nil
        if !waitingForStop { vpnCommand?.cancel() }
    }

    func cancelVPNCommand() async {
        retryTask?.cancel()
        launchCoordinator.beforeManualCommand()
        cancelDestination()
        await vpnCommand?.value
    }

    func startSelectedProfile() async {
        if let reason = selectedProfileStartErrorKey { alertMessage = t(reason); return }
        guard case .connect = action(for: selectedID) else { return }
        performVPNAction(for: selectedID)
        await vpnCommand?.value
    }

    func canDelete(_ id: UUID) -> Bool {
        libraryState != .failed && libraryState != .loading && !historyBusy && !orderBusy && vpnCommand == nil &&
            (!vpn.active || (activeID != nil && activeID != id)) &&
            (!vpn.usesPacketTunnel || (vpn.reachable && recoveryReasonKey == nil))
    }

    func t(_ key: String) -> String { Localization.text(key, language: language) }

    func load(selecting requested: UUID? = nil) async {
        loadGeneration += 1
        let generation = loadGeneration
        libraryState = .loading
        do {
            let snapshot = try await library.load()
            guard generation == loadGeneration else { return }
            profiles = snapshot.profiles
            let candidate = requested ?? selectedID
            selectedID = profiles.contains(where: { $0.id == candidate }) ? candidate : nil
            libraryState = snapshot.unreadableCount == 0 ? .ready : .partial(snapshot.unreadableCount)
            refreshAutoConnect()
        } catch {
            guard generation == loadGeneration else { return }
            profiles = []
            selectedID = nil
            libraryState = .failed
            record(t("File operation failed"))
        }
    }

    func orderWarning(_ message: String) async {
        alertMessage = t(message)
    }

    func add(name: String, key: String, sshIdentityFile: URL? = nil, sshKnownHostsFile: URL? = nil) async -> Bool {
        let attemptID = UUID()
        record(DiagnosticEvent(source: .gui, kind: .profileAdd, outcome: .started, attemptID: attemptID))
        var outcome: DiagnosticEvent.Outcome = .failed
        defer { record(DiagnosticEvent(source: .gui, kind: .profileAdd, outcome: outcome, attemptID: attemptID)) }
        do {
            var document = try ConfigDocument.new(name: name, key: key)
            if document.accessProtocol == .ssh, let sshIdentityFile {
                document.set("AccessKey", "IdentityFile", sshIdentityFile.path)
            }
            if document.accessProtocol == .ssh, let sshKnownHostsFile {
                document.set("AccessKey", "KnownHostsFile", sshKnownHostsFile.path)
            }
            let profile = try await library.add(document, orderWarning: orderWarning)
            await load(selecting: profile.id)
            record(t("Profile added"))
            outcome = .success
            return true
        } catch {
            switch error {
            case is CancellationError: outcome = .cancelled
            case is ProfileError: outcome = .rejected
            default: outcome = .failed
            }
            report(error); return false
        }
    }

    func create(_ document: ConfigDocument) async -> Bool {
        guard !validationBusy else { return false }
        validationBusy = true
        defer { validationBusy = false }
        let attemptID = UUID()
        record(DiagnosticEvent(source: .gui, kind: .profileCreate, outcome: .started, attemptID: attemptID))
        var outcome: DiagnosticEvent.Outcome = .failed
        defer { record(DiagnosticEvent(source: .gui, kind: .profileCreate, outcome: outcome, attemptID: attemptID)) }
        guard let coreCLI = validationCLI else {
            outcome = .unavailable
            alertMessage = t("Core validation is unavailable")
            return false
        }
        do {
            let profile = try await library.add(document, orderWarning: orderWarning) { url in
                await MainActor.run {
                    self.record(DiagnosticEvent(source: .coreCLI, kind: .validation, outcome: .started, attemptID: attemptID))
                }
                _ = try await coreCLI.validate(fileURL: url)
                await MainActor.run {
                    self.record(DiagnosticEvent(source: .coreCLI, kind: .validation, outcome: .success, attemptID: attemptID))
                }
            }
            await load(selecting: profile.id)
            record(t("Profile added"))
            outcome = .success
            return true
        } catch {
            switch error {
            case is CancellationError, CoreCLIError.cancelled: outcome = .cancelled
            case CoreCLIError.launch: outcome = .unavailable
            case CoreCLIError.timedOut: outcome = .timedOut
            case is CoreCLIError, is EditorSaveError, is ProfileError: outcome = .rejected
            default: outcome = .failed
            }
            let key: String
            switch error {
            case is CancellationError, CoreCLIError.cancelled: key = "Core validation cancelled"
            case CoreCLIError.launch: key = "Core validation is unavailable"
            case CoreCLIError.timedOut: key = "Core validation timed out"
            case is CoreCLIError: key = "Core rejected the configuration"
            case is EditorSaveError: key = "Staged profile changed; try saving again"
            default: report(error); return false
            }
            alertMessage = t(key)
            return false
        }
    }

    func addInput(name: String, input: String, sshIdentityFile: URL? = nil, sshKnownHostsFile: URL? = nil) async -> Bool {
        if let url = ProfileInput.fileURL(input) {
            let attemptID = UUID()
            record(DiagnosticEvent(source: .gui, kind: .profileImport, outcome: .started, attemptID: attemptID))
            var outcome: DiagnosticEvent.Outcome = .failed
            defer { record(DiagnosticEvent(source: .gui, kind: .profileImport, outcome: outcome, attemptID: attemptID)) }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if try await importWireGuard(file: url, name: name) { outcome = .success; return true }
                let profile = try await library.importFile(url, orderWarning: orderWarning)
                await load(selecting: profile.id)
                record(t("Profile imported"))
                outcome = .success
                return true
            } catch {
                switch error {
                case is CancellationError: outcome = .cancelled
                case is ProfileError: outcome = .rejected
                default: outcome = .failed
                }
                report(error); return false
            }
        }
        if AddProfileDraft.wireGuardInput(input) != nil {
            do {
                try await importWireGuard(input: input, name: name)
                return true
            } catch {
                alertMessage = t("Core rejected the configuration")
                return false
            }
        }
        return await add(name: name, key: ProfileInput.normalized(input), sshIdentityFile: sshIdentityFile,
                         sshKnownHostsFile: sshKnownHostsFile)
    }

    func importFile(_ url: URL) async {
        let attemptID = UUID()
        record(DiagnosticEvent(source: .gui, kind: .profileImport, outcome: .started, attemptID: attemptID))
        var outcome: DiagnosticEvent.Outcome = .failed
        defer { record(DiagnosticEvent(source: .gui, kind: .profileImport, outcome: outcome, attemptID: attemptID)) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if try await importWireGuard(file: url, name: "") { outcome = .success; return }
            let profile = try await library.importFile(url, orderWarning: orderWarning)
            await load(selecting: profile.id)
            record(t("Profile imported"))
            outcome = .success
        } catch {
            switch error {
            case is CancellationError: outcome = .cancelled
            case is ProfileError: outcome = .rejected
            default: outcome = .failed
            }
            report(error)
        }
    }

    static func defaultCoreCLI() -> CoreCLI? {
        if let path = ProcessInfo.processInfo.environment["BIMERON_CORE_EXECUTABLE"] {
            guard path.hasPrefix("/") else { return nil }
            return CoreCLI(executableURL: URL(fileURLWithPath: path))
        }
        return Bundle.main.url(forAuxiliaryExecutable: "bimeron-core").map { CoreCLI(executableURL: $0) }
    }

    func save(_ profile: StoredProfile, original: StoredProfile) async -> Bool {
        guard !validationBusy else { return false }
        validationBusy = true
        defer { validationBusy = false }
        let cli = validationCLI
        let attemptID = UUID()
        recordProfileSave(.started, attemptID: attemptID)
        do {
            guard let coreCLI = cli else {
                let message = t("Core validation is unavailable")
                alertMessage = message
                recordProfileSave(.unavailable, attemptID: attemptID, message: message)
                return false
            }
            try await library.update(profile, expectedOriginal: Data(original.document.text.utf8)) { url in
                await MainActor.run {
                    self.record(DiagnosticEvent(source: .coreCLI, kind: .validation, outcome: .started, attemptID: attemptID))
                }
                _ = try await coreCLI.validate(fileURL: url)
                await MainActor.run {
                    self.record(DiagnosticEvent(source: .coreCLI, kind: .validation, outcome: .success, attemptID: attemptID))
                }
            }
            await load(selecting: profile.id)
            recordProfileSave(.success, attemptID: attemptID, message: t("Profile saved"))
            return true
        } catch {
            let key: String
            switch error {
            case is CancellationError: key = "Core validation cancelled"
            case CoreCLIError.cancelled: key = "Core validation cancelled"
            case CoreCLIError.launch: key = "Core validation is unavailable"
            case CoreCLIError.timedOut: key = "Core validation timed out"
            case is CoreCLIError: key = "Core rejected the configuration"
            case is EditorSaveError: key = "Profile changed; reopen it before saving"
            default:
                recordProfileSave(.failed, attemptID: attemptID)
                report(error); return false
            }
            let message = t(key)
            alertMessage = message
            let outcome: DiagnosticEvent.Outcome
            switch error {
            case is CancellationError, CoreCLIError.cancelled: outcome = .cancelled
            case CoreCLIError.launch: outcome = .unavailable
            case CoreCLIError.timedOut: outcome = .timedOut
            default: outcome = .rejected
            }
            recordProfileSave(outcome, attemptID: attemptID, message: message)
            return false
        }
    }

    func moveSelected(by offset: Int) async {
        guard libraryAvailable, !orderBusy, !historyBusy, let selectedID,
              let index = profiles.firstIndex(where: { $0.id == selectedID }),
              profiles.indices.contains(index + offset) else { return }
        let generation = loadGeneration
        orderBusy = true
        defer { orderBusy = false }
        do {
            let moved = try await library.move(selectedID, by: offset)
            guard generation == loadGeneration, libraryAvailable else { return }
            profiles = moved
            if !moved.contains(where: { $0.id == self.selectedID }) { self.selectedID = nil }
        } catch {
            if generation == loadGeneration { report(error) }
        }
    }

    private func deletionFailed(_ error: Error) async {
        await load()
        if case ProfileDeletionError.conflict(let savedCopy) = error {
            let conflict = t("The profile changed. Check the refreshed list.")
            alertMessage = savedCopy.map { conflict + " " + t("Saved copy") + " " + $0.uuidString + ".conf" } ?? conflict
        } else {
            report(error)
        }
    }

    func delete(_ profile: StoredProfile) async {
        guard canDelete(profile.id) else { return }
        let nextSelection: UUID? = {
            guard selectedID == profile.id,
                  let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return selectedID }
            if index > 0 { return profiles[index - 1].id }
            return profiles.dropFirst().first?.id
        }()
        historyBusy = true
        defer { historyBusy = false }
        do {
            let created = try await library.delete(profile)
            deletedProfiles.append((profile, created))
            restoredProfiles.removeAll()
            self.selectedID = nextSelection
            await load()
            record(t("Profile removed"))
        } catch { await deletionFailed(error) }
    }

    func undoDelete() async {
        guard canUndoDelete, !orderBusy, let entry = deletedProfiles.last else { return }
        historyBusy = true
        defer { historyBusy = false }
        do {
            let restored = try await library.restore(entry.profile, created: entry.created)
            deletedProfiles.removeLast()
            restoredProfiles.append((restored, entry.created))
            await load(selecting: entry.profile.id)
            record(t("Profile removal undone"))
        } catch { report(error) }
    }

    func redoDelete() async {
        guard canRedoDelete, let entry = restoredProfiles.last, canDelete(entry.profile.id) else { return }
        historyBusy = true
        defer { historyBusy = false }
        do {
            try await library.delete(entry.profile)
            restoredProfiles.removeLast()
            deletedProfiles.append(entry)
            if selectedID == entry.profile.id { selectedID = nil }
            await load()
            record(t("Profile removal redone"))
        } catch { await deletionFailed(error) }
    }

    func record(_ message: String) {
        diagnosticHistory.append(message)
    }

    func clearLog() {
        diagnosticHistory.clear()
        connection.clearJournal()
    }

    func diagnosticSnapshot() -> DiagnosticSnapshot {
        DiagnosticSnapshot(entries: log, profileCount: profiles.count)
    }

    func record(_ event: DiagnosticEvent) {
        diagnosticHistory.append(event.outcome.rawValue, event: event)
    }

    private func recordProfileSave(_ outcome: DiagnosticEvent.Outcome, attemptID: UUID, message: String? = nil) {
        let event = DiagnosticEvent(source: .gui, kind: .profileSave, outcome: outcome, attemptID: attemptID)
        diagnosticHistory.append(message ?? outcome.rawValue, event: event)
    }

    func report(_ error: Error) {
        let message: String
        if error is EditorSaveError {
            message = t("Profile changed; reopen it before saving")
        } else if let failure = error as? ProfileError {
            switch failure {
            case .invalidUTF8: message = t("File must be UTF-8")
            case .tooLarge: message = t("Configuration exceeds 64 KiB")
            case .syntax(let line): message = t("Syntax error on line") + " \(line)"
            case .duplicate(let field): message = t("Duplicate field") + ": \(field)"
            case .missing(let field): message = t("Missing field") + ": \(field)"
            case .invalid(let field): message = t("Check field") + ": \(field)"
            case .unreadableKey: message = t("Could not read key file")
            }
        } else {
            message = t("File operation failed")
        }
        alertMessage = message
        record(message)
    }
}
