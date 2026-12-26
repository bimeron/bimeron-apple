import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    let quit: () -> Void
    var geoServices: GeoDatabaseServices? = nil
    @State private var showDatabases = false
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @State private var exportSnapshot: DiagnosticSnapshot?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(model.t("Settings"))
                        .font(.system(size: 24, weight: .bold))
                    Spacer()
                    Button(model.t("Installed databases")) { showDatabases = true }
                        .buttonStyle(SettingsOutlineButtonStyle())
                }
                Text(model.t("Application behavior, auto-connect, and Bimeron maintenance."))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(model.t("Application")).font(.headline)
                        Spacer()
                        if let status = model.settingsVPNStatus {
                            if status == .connected {
                                Label(model.t(status.rawValue), systemImage: "checkmark.shield")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(model.t(status.rawValue)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack {
                        Text(model.t("Theme"))
                        Spacer()
                        Picker(model.t("Theme"), selection: $model.theme) {
                            Text(model.t("System")).tag(AppTheme.system)
                            Text(model.t("Light")).tag(AppTheme.light)
                            Text(model.t("Dark")).tag(AppTheme.dark)
                        }
                        .labelsHidden()
                        .frame(width: 190, alignment: .trailing)
                    }
                    HStack {
                        Text(model.t("Language"))
                        Spacer()
                        Picker(model.t("Language"), selection: Binding(
                            get: { model.language },
                            set: { model.proposeLanguage($0) }
                        )) {
                            Text(model.t("English")).tag("en")
                            Text(model.t("Russian")).tag("ru")
                        }
                        .labelsHidden()
                        .frame(width: 190, alignment: .trailing)
                    }
                    if model.authorizeNotifications != nil {
                        Toggle(model.t("Show system notifications"), isOn: Binding(
                            get: { model.launchCoordinator.services.notifications },
                            set: { enabled in Task { await setNotifications(enabled) } }))
                            .disabled(model.launchCoordinator.services.requestingNotifications)
                        if model.launchCoordinator.services.requestingNotifications {
                            ProgressView(model.t("Waiting for notification permission")).controlSize(.small)
                        } else if model.launchCoordinator.services.notificationsDenied {
                            Text(model.t("System notifications are not allowed")).foregroundStyle(.secondary)
                            Button(model.t("Open Notification Settings")) {
                                openSystemSettings(.notifications) { openURL($0) }
                            }
                            .buttonStyle(SettingsOutlineButtonStyle())
                        }
                    }
                    Divider()
                    if model.applyLoginRegistration != nil {
                        Toggle(model.t("Launch Bimeron with macOS"), isOn: Binding(
                            get: { loginRegistrationRequested },
                            set: { enabled in Task { await setLoginRegistration(enabled) } }))
                            .disabled(model.launchCoordinator.services.changingLogin || model.launchCoordinator.services.login == .unavailable)
                        if model.launchCoordinator.services.changingLogin {
                            ProgressView(model.t("Updating login registration")).controlSize(.small)
                        } else if model.launchCoordinator.services.login == .requiresApproval {
                            Text(model.t("Approve Bimeron in Login Items")).foregroundStyle(.secondary)
                        } else if model.launchCoordinator.services.login == .unavailable {
                            Text(model.t("Login registration is unavailable")).foregroundStyle(.secondary)
                        }
                        if let failure = model.launchCoordinator.services.loginChangeFailure {
                            Text(model.t(failure == .enable
                                         ? "Could not register Bimeron at login"
                                         : "Could not remove Bimeron from Login Items"))
                                .foregroundStyle(.secondary)
                            if failure == .enable {
                                Text(model.t("Try opening Bimeron from Applications, then check Login Items in System Settings."))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if model.launchCoordinator.services.login == .requiresApproval ||
                            model.launchCoordinator.services.loginChangeFailure != nil {
                            Button(model.t("Open Login Items")) {
                                openSystemSettings(.loginItems) { openURL($0) }
                            }
                            .buttonStyle(SettingsOutlineButtonStyle())
                        }
                    }
                    HStack {
                        Toggle(model.t("Connect automatically on launch"), isOn: $model.launchPreferences.autoConnect)
                        Spacer(minLength: 12)
                        Picker(model.t("Auto-connect profile"), selection: $model.launchPreferences.profileID) {
                            Text(model.t("Select a profile")).tag(UUID?.none)
                            if let id = model.launchPreferences.profileID,
                               !model.autoConnectProfiles.contains(where: { $0.id == id }) {
                                Text(model.t("Profile unavailable")).tag(Optional(id))
                            }
                            ForEach(model.autoConnectProfiles) { profile in
                                Text(profile.document.name).tag(Optional(profile.id))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190, alignment: .trailing)
                        .disabled(!model.libraryAvailable)
                    }
                    if model.libraryAvailable, let id = model.launchPreferences.profileID,
                       !model.autoConnectProfiles.contains(where: { $0.id == id }) {
                        Text(model.t("Choose an available profile to connect at launch."))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border(colorScheme)))

                // Detailed statistics panel intentionally hidden until its placement is decided (user, 2026-11-05).
                // StatisticsView(snapshot: model.connection.statistics, translate: model.t, locale: Locale(identifier: model.language))
            }
            .frame(maxWidth: 800, alignment: .leading)
            .padding(.horizontal, 27)
            .padding(.bottom, 19)
            .padding(.top, 27)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button(model.t("Save diagnostics report…")) { exportSnapshot = model.diagnosticSnapshot() }
                Spacer()
                Button(model.t("Quit Bimeron"), role: .destructive, action: quit)
            }
            .buttonStyle(SettingsOutlineButtonStyle())
            .frame(maxWidth: 800)
            .padding(.horizontal, 27)
            .padding(.top, 8)
            .padding(.bottom, 19)
            .frame(maxWidth: .infinity)
            .background(AppPalette.canvas(colorScheme))
        }
        .sheet(isPresented: $showDatabases) {
            VStack(spacing: 0) {
                Text(model.t("Installed databases"))
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(AppPalette.canvas(colorScheme))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(AppPalette.border(colorScheme)).frame(height: 1)
                    }
                VStack(alignment: .trailing, spacing: 12) {
                    ScrollView {
                        GeoDatabaseSettings(services: geoServices, translate: model.t, showsTitle: false)
                            .environment(\.locale, Locale(identifier: model.language))
                    }
                    Button(model.t("Done")) { showDatabases = false }
                        .buttonStyle(SettingsOutlineButtonStyle())
                }
                .padding(16)
            }
            .frame(width: 581, height: 360)
        }
        .alert(model.t("Change language"), isPresented: Binding(
            get: { model.pendingLanguage != nil },
            set: { if !$0 { model.resolveLanguageChange(apply: false) } }
        )) {
            Button(model.t("Apply")) { model.resolveLanguageChange(apply: true) }
            Button(model.t("Cancel"), role: .cancel) { model.resolveLanguageChange(apply: false) }
        } message: {
            Text(model.t("Apply the new language to the current session?"))
        }
        .onDisappear { model.resolveLanguageChange(apply: false) }
        .sheet(item: $exportSnapshot) { snapshot in
            DiagnosticExportView(model: model, snapshot: snapshot)
        }
    }

    enum SystemSettingsPane: String {
        case notifications = "com.apple.Notifications-Settings.extension"
        case loginItems = "com.apple.LoginItems-Settings.extension"
    }

    func openSystemSettings(_ pane: SystemSettingsPane, open: (URL) -> Void) {
        guard let url = URL(string: "x-apple.systempreferences:" + pane.rawValue) else { return }
        open(url)
    }

    func setNotifications(_ enabled: Bool) async {
        guard let authorize = model.authorizeNotifications else { return }
        await model.launchCoordinator.services.setNotifications(enabled, authorize: authorize)
        model.launchPreferences.notifications = model.launchCoordinator.services.notifications
    }

    var loginRegistrationRequested: Bool {
        let registration = model.launchCoordinator.services.login
        return registration == .enabled || registration == .requiresApproval
    }

    func setLoginRegistration(_ enabled: Bool) async {
        guard let apply = model.applyLoginRegistration else { return }
        await model.launchCoordinator.services.setLogin(enabled, apply: apply)
    }
}

private struct SettingsOutlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(AppPalette.surface(colorScheme), in: shape)
            .overlay {
                shape.strokeBorder(AppPalette.border(colorScheme))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
    }
}
