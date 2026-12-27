import Foundation
import ServiceManagement
import Testing
@testable import BimeronApp

@Test @MainActor func settingsActionsKeepLoginAutoConnectAndNotificationsIndependent() async throws {
    let settings = try IsolatedAppSettings()
    var loginRequests: [Bool] = []
    var permissionRequests = 0
    var permissionGranted = false
    let model = try isolatedActionModel(settings: settings,
                         applyLoginRegistration: { enabled in
        loginRequests.append(enabled)
        return enabled ? .requiresApproval : .disabled
    }, authorizeNotifications: {
        permissionRequests += 1
        return permissionGranted
    })
    let view = SettingsView(model: model, quit: { Issue.record("Settings actions must not quit") })
    let selected = UUID()
    model.launchPreferences.profileID = selected
    model.launchPreferences.autoConnect = true

    await view.setLoginRegistration(true)
    #expect(model.launchCoordinator.services.login == .requiresApproval)
    #expect(view.loginRegistrationRequested)
    #expect(permissionRequests == 0)

    await view.setNotifications(true)
    #expect(!model.launchCoordinator.services.notifications)
    #expect(model.launchCoordinator.services.notificationsDenied)
    #expect(!model.launchPreferences.notifications)
    permissionGranted = true
    await view.setNotifications(true)
    #expect(model.launchCoordinator.services.notifications)
    #expect(model.launchPreferences.notifications)
    #expect(!model.launchCoordinator.services.notificationsDenied)

    await view.setLoginRegistration(false)
    #expect(model.launchCoordinator.services.login == .disabled)
    #expect(!view.loginRegistrationRequested)
    #expect(model.launchPreferences.notifications)
    await view.setNotifications(false)
    #expect(!model.launchPreferences.notifications)
    #expect(permissionRequests == 2)
    #expect(loginRequests == [true, false])
    #expect(model.launchPreferences.autoConnect && model.launchPreferences.profileID == selected)
    #expect(model.vpnCommand == nil)
}


@Test @MainActor func settingsRoutesSystemActionsThroughInjectedOpener() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let view = SettingsView(model: model, quit: { Issue.record("Unexpected Quit") })
    var opened: [String] = []
    view.openSystemSettings(.loginItems) { opened.append($0.absoluteString) }
    view.openSystemSettings(.notifications) { opened.append($0.absoluteString) }
    #expect(opened == [
        "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
        "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
    ])
}

@Test @MainActor func loginMissingRecordAllowsExplicitRegistrationAndRetry() async throws {
    let settings = try IsolatedAppSettings()
    var status = SMAppService.Status.notFound
    var writes = 0
    let adapter = LoginItemAdapter(status: { LoginItemAdapter.registration(for: status) }, register: {
        writes += 1
        if writes == 1 { throw CocoaError(.fileWriteNoPermission) }
        status = .enabled
    }, unregister: { Issue.record("No removal requested") })
    let model = try isolatedActionModel(settings: settings, applyLoginRegistration: adapter.apply)
    let view = SettingsView(model: model, quit: {})
    let services = model.launchCoordinator.services
    services.readLogin(adapter.status)
    #expect(services.login == .notFound && !view.loginRegistrationRequested)
    #expect(writes == 0)
    await view.setLoginRegistration(true)
    #expect(writes == 1 && services.loginChangeFailure == .enable)
    #expect(!view.loginRegistrationRequested)
    await view.setLoginRegistration(true)
    #expect(writes == 2 && services.loginChangeFailure == nil)
    #expect(view.loginRegistrationRequested)
    #expect(!model.launchPreferences.autoConnect)
}
