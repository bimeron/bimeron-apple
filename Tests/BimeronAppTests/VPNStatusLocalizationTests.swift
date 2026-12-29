import BimeronDaemon
import Foundation
import Testing
@testable import BimeronApp

@Test(arguments: ["en", "ru"])
func vpnStateLabelsKeepCleanupAndFailureMeaningWithoutImplementationName(language: String) {
    let labels = [
        ("Core: unknown or unavailable", "Connection status unknown or unavailable", "Состояние подключения неизвестно или недоступно"),
        ("Core: disconnected", "Not connected", "Не подключено"),
        ("Core: connected", "Connected", "Подключено"),
        ("Core: connecting", "Connecting…", "Подключение…"),
        ("Core: reconnecting", "Reconnecting…", "Переподключение…"),
        ("Core: stopping; cleanup pending", "Disconnecting; cleanup pending", "Отключение; ожидается очистка"),
        ("Core: error; cleanup unconfirmed", "Connection error; cleanup unconfirmed", "Ошибка подключения; очистка не подтверждена"),
        ("Core: connection failed", "Connection failed", "Ошибка подключения")
    ]
    for (key, en, ru) in labels {
        let displayed = Localization.text(key, language: language)
        #expect(displayed == (language == "ru" ? ru : en))
        #expect(!displayed.contains("Core"))
    }
    // Core identification remains available in About and technical diagnostics.
    #expect(Localization.text("Core version", language: language) == (language == "ru" ? "Версия ядра" : "Core version"))
    #expect(Localization.text("Core reports a connected VPN session.", language: language).contains("Core"))
}

@Test(arguments: ["en", "ru"])
@MainActor func menuUsesLocalizedVPNStatesIncludingBoundBackoff(language: String) throws {
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection(client: DaemonClient(exchange: { _ in
        Issue.record("Status fixture must not contact a daemon"); throw DaemonError.unavailable
    }), launch: { Issue.record("Status fixture must not launch Core") })
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, preferredLanguages: [language], connection: connection)
    let states: [(LifecycleState, String)] = [
        (.unknown, "Core: unknown or unavailable"), (.stopped, "Not connected"),
        (.connected, "Core: connected"), (.starting, "Core: connecting"), (.connecting, "Core: connecting"),
        (.reconnecting, "Core: reconnecting"), (.stopping, "Core: stopping; cleanup pending"),
        (.cleanupUnconfirmed, "Core: error; cleanup unconfirmed"), (.failed, "Not connected")
    ]
    for (state, key) in states {
        let active = [.connected, .starting, .connecting, .reconnecting, .stopping].contains(state)
        connection.observePacketCleanup(nil, state: state, active: active, reachable: true)
        #expect(model.menuBarStatusLabel == model.t(key))
        #expect(!model.menuBarStatusLabel.contains("Core"))
        let summary = MenuBarConnectionSummary(state: state, status: model.menuBarStatusLabel,
            statistics: nil, recovery: nil, locale: Locale(identifier: language), translate: model.t)
        #expect(summary.status == model.t("Status") + ": " + model.t(key))
        #expect(!summary.status.contains("Core"))
    }
    let recovering = MenuBarConnectionSummary(state: .connected, status: model.t("Connected"), statistics: nil,
        recovery: .init(state: "reconnecting", reason: "fixture-private-details", attempt: 2, waitSeconds: 3),
        locale: Locale(identifier: language), translate: model.t)
    #expect(recovering.status == model.t("Status") + ": " + model.t("Core: reconnecting"))
    #expect(recovering.attempt != nil && recovering.wait != nil)
    #expect(!recovering.status.contains("Core") && !recovering.status.contains("fixture-private-details"))
}

@Test(arguments: ["en", "ru"])
@MainActor func cleanupErrorRetainsRecoveryBarrierAndExplainsFailureWithoutCore(language: String) throws {
    let settings = try IsolatedAppSettings()
    let connection = CoreConnection()
    let model = AppModel(coreCLI: nil, defaults: settings.defaults, preferredLanguages: [language], connection: connection)
    let key = "Core could not finish stopping the connection. Check the failure reason and connection status."
    let expected = language == "ru"
        ? "Не удалось завершить отключение. Проверьте причину ошибки и состояние подключения."
        : "Could not finish disconnecting. Check the failure reason and connection status."
    for reason in ["timeout", "cleanup_failed"] {
        connection.observePacketCleanup(.failed(reason), state: .stopped, active: false, reachable: true)
        #expect(connection.recoveryReasonKey == key)
        #expect(model.t(try #require(model.recoveryReasonKey)) == expected)
        #expect(!expected.contains("Core"))
        #expect(model.profilesStatusKey == "VPN recovery required")
        #expect(!connection.canStart)
    }
}
