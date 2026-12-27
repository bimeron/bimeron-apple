import AppKit
import Network
import UserNotifications

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let network = NWPathMonitor()
    private var online = false
    private var awake = true

    lazy var model: AppModel = {
        let connection = CoreConnection()
        let login = LoginItemAdapter.system
        let notifications = VPNNotificationAdapter.system
        return AppModel(connection: connection, launchReadiness: { [weak self, weak connection] in
            guard let self, let connection else { return (.unknown, false, false) }
            let tunnel: LaunchPolicy.Tunnel
            if connection.active || [.connecting, .connected, .reconnecting, .starting, .stopping].contains(connection.state) {
                tunnel = .occupied
            } else if connection.recoveryReasonKey != nil || connection.state == .cleanupUnconfirmed {
                tunnel = .cleanupRequired
            } else if connection.reachable, connection.state == .stopped, connection.canStart {
                tunnel = .cleanlyDisconnected
            } else {
                tunnel = .unknown
            }
            return (tunnel, self.online, self.awake)
        }, loginStatus: login.status, notificationStatus: notifications.authorizationGranted,
        deliverNotice: { [weak self] event in
            guard let self else { return false }
            return await notifications.deliver(event, translate: self.model.t)
        }, applyLoginRegistration: login.apply, authorizeNotifications: notifications.requestPermission,
        applyTheme: { NSApp.appearance = $0.appearance })
    }()
    private let quitPreparation = TunnelCommand()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        network.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.online = online
                if online { await self.model.connection.refresh() }
                self.model.refreshAutoConnect()
            }
        }
        network.start(queue: DispatchQueue(label: "org.bimeron.launch-network"))
        UNUserNotificationCenter.current().delegate = self
        model.beginObserving()
    }

    @objc private func willSleep(_ notification: Notification) {
        awake = false
        model.refreshAutoConnect()
    }

    @objc private func didWake(_ notification: Notification) {
        online = network.currentPath.status == .satisfied
        Task {
            await model.connection.refresh()
            awake = true
            model.refreshAutoConnect()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshSystemLaunchStatus()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        VPNNotice(rawValue: notification.request.content.categoryIdentifier) == nil ? [] : [.banner]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        await openNotice(action: response.actionIdentifier,
                         route: response.notification.request.content.categoryIdentifier)
    }

    private func openNotice(action: String, route: String) {
        Self.receiveNotice(action: action, route: route, model: model)
    }

    static func receiveNotice(action: String, route: String, model: AppModel) {
        guard action == UNNotificationDefaultActionIdentifier else { return }
        LaunchServices.open(route) { model.pendingNotificationPage = $0 }
    }

    static func showPendingNotice(model: AppModel, openMainWindow: () -> Void) {
        guard !model.presentingSheet, let page = model.pendingNotificationPage else { return }
        model.pendingNotificationPage = nil
        model.page = page
        openMainWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        network.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.endObserving()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.quitting else { return .terminateLater }
        let expected = model.connection.stopTarget
        let deadline = ContinuousClock.now + .seconds(15)
        model.launchCoordinator.beforeManualCommand()
        model.quitting = true
        model.cancelRetry()
        Task {
            guard await QuitDecision.prepare(using: quitPreparation, deadline: deadline, refresh: {
                await self.model.cancelVPNCommand()
                try Task.checkCancellation()
                await self.model.connection.refreshForQuit()
            }) else {
                model.quitting = false
                sender.reply(toApplicationShouldTerminate: false)
                Self.showQuitStopFailure(.preparationTimedOut, translate: model.t)
                return
            }
            guard QuitDecision.needsConfirmation(reachable: model.connection.reachable,
                                                 active: model.connection.active) else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            sender.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = model.t("Quit with an active VPN session?")
            alert.addButton(withTitle: model.t("Quit")).keyEquivalent = "\r"
            let disconnect = alert.addButton(withTitle: model.t("Disconnect and quit"))
            disconnect.hasDestructiveAction = true
            disconnect.keyEquivalent = ""
            alert.addButton(withTitle: model.t("Cancel")).keyEquivalent = "\u{1b}"
            let choice: QuitDecision.Choice = switch alert.runModal() {
            case .alertFirstButtonReturn: .keepRunning
            case .alertSecondButtonReturn: .disconnect
            default: .cancel
            }
            let deadline = ContinuousClock.now + .seconds(15)
            @MainActor func stop() async -> String? {
                self.model.launchCoordinator.beforeStop()
                return await self.model.stopVPN(expected: expected, deadline: deadline)
            }
            @MainActor func canRetry() -> Bool {
                QuitDecision.canRetryStop(expected: expected, current: model.connection.stopTarget,
                                          ready: model.connection.reachable && model.connection.canStop,
                                          recoveryReason: model.connection.recoveryReasonKey,
                                          now: .now, deadline: deadline)
            }
            let outcome = await Self.resolveQuit(choice, stop: stop, recoveryReason: {
                self.model.connection.recoveryReasonKey
            }, retryBlock: {
                if canRetry() { return nil }
                if ContinuousClock.now >= deadline { return .stopTimedOut }
                if self.model.connection.stopTarget != expected { return .targetChanged }
                return .cleanupUnconfirmed
            }, translate: model.t)
            model.quitting = false
            sender.reply(toApplicationShouldTerminate: outcome == .terminate)
        }
        return .terminateLater
    }

    @MainActor static func resolveQuit(
        _ choice: QuitDecision.Choice,
        stop: @MainActor () async -> String?,
        recoveryReason: @MainActor () -> String?,
        retryBlock: @MainActor () -> QuitStopFailure?,
        translate: (String) -> String,
        present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    ) async -> QuitDecision.Outcome {
        let outcome = await QuitDecision.resolve(choice, stop: stop)
        guard case .error(let key) = outcome else { return outcome }
        let failure = QuitStopFailure(stopError: key, recoveryReason: recoveryReason())
        guard showQuitStopFailure(failure, canRetry: retryBlock() == nil,
                                  translate: translate, present: present) else { return outcome }
        if let blocked = retryBlock() {
            showQuitStopFailure(blocked, translate: translate, present: present)
            return outcome
        }
        let retry = await QuitDecision.resolve(.disconnect, stop: stop)
        if case .error(let retryKey) = retry {
            showQuitStopFailure(QuitStopFailure(stopError: retryKey, recoveryReason: recoveryReason()),
                                translate: translate, present: present)
        }
        return retry
    }

    @discardableResult
    @MainActor private static func showQuitStopFailure(
        _ failure: QuitStopFailure, canRetry: Bool = false, translate: (String) -> String,
        present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    ) -> Bool {
        var expanded = false
        while true {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = translate("VPN stop could not be verified. The app will stay open.")
            if expanded {
                alert.informativeText = failure.details.map(translate).joined(separator: "\n\n")
            }
            alert.addButton(withTitle: translate("OK"))
            let toggle = alert.addButton(withTitle: translate(expanded ? "Hide Details…" : "Show Details…"))
            toggle.keyEquivalent = ""
            if canRetry {
                let retry = alert.addButton(withTitle: translate("Retry"))
                retry.keyEquivalent = ""
            }
            switch present(alert) {
            case .alertThirdButtonReturn: return canRetry
            case .alertSecondButtonReturn: break
            default: return false
            }
            expanded.toggle()
        }
    }

}
