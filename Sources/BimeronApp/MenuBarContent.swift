import BimeronDaemon
import BimeronModel
import BimeronStatistics
import SwiftUI

struct MenuBarContent: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let summary = connectionSummary
        Text(summary.status)
            .help(summary.status)
        if let endpoint = model.menuBarEndpoint { Text(endpoint) }
        if model.connection.state == .unknown {
            Button(model.t("Retry")) { Task { await model.refreshVPNStatus() } }
                .disabled(!model.canRefreshVPNStatus)
        }
        if let reason = model.recoveryReasonKey {
            Text(model.t(reason))
            if model.canRecover { Button(model.t("Recover VPN")) { Task { await model.confirmVPNRecovery() } } }
        } else if let error = model.commandErrorKey ?? model.connection.actionErrorKey {
            Text(model.t(error))
        }
        if let attempt = summary.attempt { Text(attempt) }
        if let wait = summary.wait { Text(wait) }
        if let retry = retryCommand {
            Button(model.t("Retry Now"), action: retry)
        }
        Divider()
        ForEach(visibleProfiles) { profile in
            let command = vpnCommand(for: profile.id)
            Button {
                command?()
            } label: {
                let label = profileLabel(for: profile)
                if label.checked {
                    Label(label.title, systemImage: "checkmark")
                } else {
                    Text(label.title)
                }
            }
            .disabled(command == nil)
        }
        if model.canCancelPendingConnection || ((model.action(for: nil) != nil) && (!model.libraryAvailable || !model.profiles.contains(where: { $0.id == model.menuCurrentProfileID }))) {
            let command = vpnCommand(for: nil)
            Button(model.t(model.canCancelPendingConnection ? "Cancel" : "Disconnect")) {
                command?()
            }
                .disabled(command == nil)
        }
        switch model.libraryState {
        case .loading: Text(model.t("Loading profiles…"))
        case .partial: Text(model.t("Some profiles could not be read"))
        case .failed: Button(model.t("Retry")) { Task { await model.load() } }
        case .ready:
            if model.profiles.isEmpty { Text(model.t("No profiles yet")) }
        }
        Divider()
        if !model.subscriptionController.menuRows.isEmpty {
            Menu(model.t("Subscriptions")) {
                ForEach(model.subscriptionController.menuRows) { row in
                    Button(LocalXrayView.displayName(row.name)) {
                        guard !model.presentingSheet, !model.quitting else { return }
                        model.page = .profiles
                        model.requestedSubscriptionID = row.id
                        openWindow(id: "main")
                        NSApp.activate()
                    }
                }
            }
            .disabled(model.presentingSheet || model.quitting)
        }
        Button(model.t("Open Bimeron")) {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button(model.t("Add profile")) {
            guard model.canAdd else { return }
            model.page = .profiles
            model.showAdd = true
            openWindow(id: "main")
            NSApp.activate()
        }
        .disabled(!model.canAdd)
        Button(model.t("Quit Bimeron")) { NSApp.terminate(nil) }
    }

    var connectionSummary: MenuBarConnectionSummary {
        MenuBarConnectionSummary(
            state: model.menuTransitionKey == nil ? model.connection.state : .unknown, status: model.menuBarStatusLabel,
            statistics: model.connection.statistics, recovery: model.launchCoordinator.recovery.facts,
            locale: Locale(identifier: model.language), translate: model.t
        )
    }

    var visibleProfiles: [StoredProfile] { model.libraryAvailable ? model.profiles : [] }
    var retryCommand: (() -> Void)? { model.retryNowCommand() }

    func profileLabel(for profile: StoredProfile) -> (title: String, checked: Bool) {
        let name = profile.document.name.contains("://") ? model.t("Profile") : profile.document.name
        if model.menuCurrentProfileID == profile.id { return (name, true) }
        if model.menuTargetProfileID == profile.id { return (name + " · " + model.t("Target profile"), false) }
        return (name, false)
    }

    func vpnCommand(for profile: UUID?) -> (() -> Void)? {
        let action = model.action(for: profile)
        let displayed = profile == nil ? action : MenuBarConnectionSummary.profileAction(action)
        guard let displayed else { return nil }
        return { model.performVPNAction(for: profile, displayed: displayed) }
    }

}


struct MenuBarConnectionSummary {
    let status: String
    let traffic: String
    let attempt: String?
    let wait: String?

    static func profileAction(_ action: AppModel.VPNAction?) -> AppModel.VPNAction? {
        // The global Cancel item owns cancellation while a switch is pending.
        if case .cancelSwitch = action { return nil }
        return action
    }

    static func isRecovering(_ state: LifecycleState, facts: VPNRecoveryFacts?) -> Bool {
        (state == .connected || state == .reconnecting) && facts?.state == "reconnecting"
    }

    init(state: LifecycleState, status: String, statistics: ConnectionStatistics?,
         recovery: VPNRecoveryFacts?, locale: Locale, translate: (String) -> String) {
        let recovering = Self.isRecovering(state, facts: recovery)
        self.status = translate("Status") + ": " + (recovering ? translate("Core: reconnecting") : status)
        let presentation = StatisticsPresentation(snapshot: statistics)
        var trafficValue = "—"
        if state == .connected, !recovering, presentation.totals != nil {
            trafficValue = presentation.compactTraffic(connected: true, locale: locale)
            if let rate = presentation.rate {
                let total = rate.bytesUpPerSecond + rate.bytesDownPerSecond
                trafficValue += " · " + StatisticsPresentation.number(total, locale: locale) + " " + translate("B/s")
            }
        }
        traffic = translate("Traffic") + ": " + trafficValue

        // ErrorStage is an untyped provider string. Only show validated numeric recovery facts.
        attempt = recovering ? recovery?.attempt.map { "\(translate("Attempt")) \($0.formatted(.number.locale(locale)))" } : nil
        wait = recovering ? recovery?.waitSeconds.map { "\(translate("Wait (seconds)")) \($0.formatted(.number.locale(locale)))" } : nil
    }
}
