import BimeronDaemon
import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@MainActor
func isolatedActionModel(settings: IsolatedAppSettings,
                         preferredLanguages: [String] = ["en"],
                         vpn: (any VPNCommands)? = nil,
                         applyTheme: @escaping (AppTheme) -> Void = { _ in },
                         applyLoginRegistration: ((Bool) async -> LoginRegistration)? = nil,
                         authorizeNotifications: (() async -> Bool)? = nil) throws -> AppModel {
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("The fixture must not contact the daemon")
        throw DaemonError.unavailable
    }), launch: {
        Issue.record("The fixture must not launch Core")
        throw DaemonError.unavailable
    })
    return AppModel(library: ProfileLibrary(directory: directory), coreCLI: nil,
                    defaults: settings.defaults, preferredLanguages: preferredLanguages,
                    connection: connection, vpn: vpn, applyLoginRegistration: applyLoginRegistration,
                    authorizeNotifications: authorizeNotifications, applyTheme: applyTheme)
}
