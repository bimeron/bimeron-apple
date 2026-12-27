import BimeronDaemon
import BimeronModel
import Foundation
import Testing
import UserNotifications
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
@MainActor func modelRecoveryEventsRouteThroughNotificationAdapterAndRetryFailedSubmission(language: String) async throws {
    let settings = try IsolatedAppSettings()
    try #require(Bundle.main.object(forInfoDictionaryKey: "RLExtensionKind") as? String != "app-extension")
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Unexpected Core request")
        throw DaemonError.unavailable
    }), launch: { Issue.record("Unexpected Core launch") })
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var submitted: [VPNNotice] = []
    var opened: [Page] = []
    let adapter = VPNNotificationAdapter(
        authorize: { Issue.record("Unexpected authorization request"); return false },
        submit: { request in
            let event = try #require(VPNNotice(rawValue: request.content.categoryIdentifier))
            submitted.append(event)
            if event == .connected {
                #expect(request.content.title == (language == "ru" ? "VPN подключён" : "VPN connected"))
            }
            #expect(request.content.body.isEmpty && request.content.userInfo.isEmpty)
            if event == .recovering, submitted.filter({ $0 == .recovering }).count == 1 {
                throw CocoaError(.userCancelled)
            }
            LaunchServices.open(request.content.categoryIdentifier) { opened.append($0) }
        }
    )
    let model = AppModel(library: ProfileLibrary(directory: directory), coreCLI: nil,
                         defaults: settings.defaults, connection: connection,
                         deliverNotice: { event in
                             await adapter.deliver(event) { Localization.text($0, language: language) }
                         })
    await model.launchCoordinator.services.readNotifications(true) { true }

    func reply(_ state: String) throws -> RecoveryPresentation.Reply {
        let json = #"{"version":1,"result":{"instance":"core","session":"vpn","attempt":1,"event_drops":0,"snapshot":{"status":{"State":"\#(state)","Attempt":1,"Session":{"id":"vpn","active":true,"mode":"vpn"}}}}}"#
        return try #require(JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(json.utf8)).acceptedResult?.recovery)
    }

    // Mirror polling while the model's delivery task finishes on the main actor.
    func observeUntilDelivered(_ reply: RecoveryPresentation.Reply, count: Int) async throws {
        for _ in 0..<1000 {
            model.refreshRecovery(reply, terminalEvent: nil)
            if opened.count >= count { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(opened.count == count)
    }

    try await observeUntilDelivered(reply("connected"), count: 1)
    try await observeUntilDelivered(reply("reconnecting"), count: 2)
    #expect(model.launchCoordinator.recovery.facts?.state == "reconnecting")

    model.refreshRecovery(nil, terminalEvent: .failed)
    for _ in 0..<1000 {
        if opened.count >= 3 { break }
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(model.launchCoordinator.recovery.facts == nil)
    #expect(submitted == [.connected, .recovering, .recovering, .failed])
    #expect(opened == [.profiles, .profiles, .log])
}

@Test @MainActor func notificationResponseOpensActualPageOnceAfterSheetCloses() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    var pagesAtWindowOpen: [Page] = []
    func deliver(_ action: String, _ route: String) {
        AppDelegate.receiveNotice(action: action, route: route, model: model)
    }
    func updateWindow() {
        AppDelegate.showPendingNotice(model: model) { pagesAtWindowOpen.append(model.page) }
    }

    model.page = .settings
    deliver(UNNotificationDismissActionIdentifier, VPNNotice.failed.rawValue)
    deliver(UNNotificationDefaultActionIdentifier, "unknown")
    updateWindow()
    #expect(model.page == .settings)
    #expect(pagesAtWindowOpen.isEmpty)

    for (event, expected) in [(VPNNotice.connected, Page.profiles), (.recovering, .profiles), (.failed, .log)] {
        model.page = .settings
        model.showAdd = true
        let previousCount = pagesAtWindowOpen.count
        deliver(UNNotificationDefaultActionIdentifier, event.rawValue)
        updateWindow()
        #expect(model.pendingNotificationPage == expected)
        #expect(model.page == .settings)
        #expect(pagesAtWindowOpen.count == previousCount)

        model.showAdd = false
        updateWindow()
        updateWindow()
        #expect(model.page == expected)
        #expect(model.pendingNotificationPage == nil)
        #expect(pagesAtWindowOpen.count == previousCount + 1)
    }
    #expect(pagesAtWindowOpen == [.profiles, .profiles, .log])
}
