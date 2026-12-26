import Foundation
import ServiceManagement
import UserNotifications

@MainActor struct LoginItemAdapter {
    var status: () -> LoginRegistration
    var register: () throws -> Void
    var unregister: () async throws -> Void

    func apply(_ enabled: Bool) async -> LoginRegistration {
        let before = status()
        do {
            switch (enabled, before) {
            case (true, .disabled), (true, .notFound): try register()
            case (false, .enabled), (false, .requiresApproval): try await unregister()
            default: break
            }
        } catch {
            // The observed status reflects changes accepted by the system.
        }
        return status()
    }

    static func registration(for status: SMAppService.Status) -> LoginRegistration {
        switch status {
        case .enabled: .enabled
        case .notRegistered: .disabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .unavailable
        }
    }

    static var system: Self {
        Self(status: { registration(for: SMAppService.mainApp.status) },
             register: { try SMAppService.mainApp.register() },
             unregister: { try await SMAppService.mainApp.unregister() })
    }
}

@MainActor struct VPNNotificationAdapter {
    var authorizationGranted: () async -> Bool = { false }
    var authorize: () async throws -> Bool
    var submit: (UNNotificationRequest) async throws -> Void
    var remove: (String) -> Void = { _ in }

    func requestPermission() async -> Bool { (try? await authorize()) == true }

    func deliver(_ event: VPNNotice, translate: @MainActor (String) -> String) async -> Bool {
        let title: String = switch event {
        case .connected: "VPN connected"
        case .disconnected: "Not connected"
        case .recovering: "Reconnecting"
        case .failed: "VPN connection failed"
        }
        let content = UNMutableNotificationContent()
        content.title = translate(title)
        content.categoryIdentifier = event.rawValue
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try Task.checkCancellation()
            try await submit(request)
            try Task.checkCancellation()
            return true
        } catch {
            if Task.isCancelled { remove(request.identifier) }
            return false
        }
    }

    static var system: Self {
        Self(authorizationGranted: {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        }, authorize: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) },
             submit: { try await UNUserNotificationCenter.current().add($0) },
             remove: { id in
                 let center = UNUserNotificationCenter.current()
                 center.removePendingNotificationRequests(withIdentifiers: [id])
                 center.removeDeliveredNotifications(withIdentifiers: [id])
             })
    }
}
