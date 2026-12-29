import BimeronCoreCLI
import Foundation
import Testing
@testable import BimeronApp

@Test @MainActor func languageSelectionAndPersistence() throws {
    let suite = "BimeronLocalizationTests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    for languages in [["en-US"], ["de-DE", "ru-RU"], []] {
        #expect(AppModel(defaults: defaults, preferredLanguages: languages).language == "en")
    }
    let model = AppModel(defaults: defaults, preferredLanguages: ["ru-RU", "en-US"])
    #expect(model.language == "ru")
    #expect(model.t("Profiles") != "Profiles")

    model.language = "en"
    #expect(defaults.string(forKey: "language") == "en")
    #expect(AppModel(defaults: defaults, preferredLanguages: ["ru-RU"]).language == "en")
    #expect(model.t("Profiles") == "Profiles")

    model.language = "ru"
    #expect(AppModel(defaults: defaults, preferredLanguages: ["en-US"]).language == "ru")
    defaults.set("unsupported", forKey: "language")
    #expect(AppModel(defaults: defaults, preferredLanguages: ["en-US"]).language == "en")
}

@Test func translationResourcesResolve() {
    for key in ["Profiles", "Settings", "Error", "Profile added", "Russian", "Protocol",
                "Paste an access link", "Supported protocols", "Show access key", "Choose file…",
                "SSH identity file", "SSH known_hosts file", "Enable ShadowTLS wrapper", "Plugin options",
                "CA certificate file", "CONNECT-UDP path", "SSH private key file (optional)", "No file selected", "File path", "Use default", "SSH known_hosts file (optional)",
                "Core validates saved configurations. Live connections are not checked.",
                "Core validation is unavailable", "Core validation cancelled", "Core validation timed out",
                "Core rejected the configuration", "Profile changed; reopen it before saving"] {
        #expect(Localization.text(key, language: "en") == key)
        #expect(Localization.text(key, language: "ru") != key)
    }
    #expect(Localization.text("Unknown key", language: "ru") == "Unknown key")
}

@Test @MainActor func integrationSettingsRemainIsolatedAndAreRemovedAfterUse() throws {
    var first: IsolatedAppSettings? = try IsolatedAppSettings()
    let suite = try #require(first?.suite)
    let defaults = try #require(first?.defaults)
    let second = try IsolatedAppSettings()
    let model = AppModel(coreCLI: nil, defaults: defaults, preferredLanguages: ["en"])
    model.language = "ru"
    model.theme = .dark
    #expect(second.defaults.string(forKey: "language") == nil)
    #expect(second.defaults.string(forKey: "theme") == nil)
    first = nil
    #expect(defaults.persistentDomain(forName: suite) == nil)
}

@Test func compactStatusHasEnglishAndRussianCopy() {
    #expect(Localization.text("Not connected", language: "en") == "Not connected")
    #expect(Localization.text("Not connected", language: "ru") == "Не подключено")
    #expect(Localization.text("Select a profile and press Start.", language: "ru") == "Выберите профиль и нажмите «Запустить».")
}

@Test @MainActor func everyConnectionAndLauncherErrorHasRussianTranslation() throws {
    let codes = ["invalid_configuration", "ikev2_requires_foreground_user_session", "session_stop_failed",
                 "cleanup_failed", "session_start_failed", "session_already_running", "stale_instance",
                 "stale_session", "daemon_shutting_down", "future_error"]
    var keys = codes.compactMap { CoreConnection.errorKey(actionError: $0) }
    for failure in [CoreLauncher.Failure.cancelled, .failed, .timeout, .incompatible] {
        keys.append(try #require(CoreConnection.errorKey(launchError: failure)))
    }
    keys.append("Bimeron needs administrator approval to install and start its development Core.")
    #expect(keys.count == codes.count + 5)
    for key in keys {
        let english = Localization.text(key, language: "en")
        let russian = Localization.text(key, language: "ru")
        if key == "Bimeron needs administrator approval to install and start its development Core." {
            #expect(english == key)
        } else {
            #expect(!english.contains("Core") && !russian.contains("Core"))
        }
        #expect(russian != english, "Missing Russian translation: \(key)")
    }
}

@Test func aboutShowsBundledCoreIdentityAndLocalizedRunningState() throws {
    let json = """
    {"version":"0.1.0-ba26-dev","revision":"baf3d0e1b061b6f1210b0d9aa040c9512fe646a1",
     "sha256":"unused","detach_sha256":"unused","production_shipping":false,
     "provenance":"local-development-untrusted"}
    """
    let manifest = try JSONDecoder().decode(BundledCoreManifest.self, from: Data(json.utf8))
    #expect(manifest.displayIdentity == "Core 0.1.0-ba26-dev (baf3d0e1)")
    #expect(Localization.text("Core running", language: "ru") == "Core запущен")
    #expect(Localization.text("Core not running", language: "ru") == "Core не запущен")
    for key in ["Core running", "Core not running", "Bundled Core information unavailable"] {
        #expect(Localization.text(key, language: "en") == key)
        #expect(Localization.text(key, language: "ru") != key)
    }
}

@Test func quitDetailsAndWebSocketRealityGuidanceHaveRussianTranslations() {
    let keys = QuitStopFailure.preparationTimedOut.details + QuitStopFailure.stopTimedOut.details
        + QuitStopFailure.cleanupUnconfirmed.details + [
            "VPN stop could not be verified. The app will stay open.",
            "Hide Details…", "Show Details…",
            "Core requires TLS for VLESS over WebSocket. Select TLS or change the transport to use REALITY."
        ]
    for key in keys {
        #expect(Localization.text(key, language: "ru") != key)
    }
}

@Test func wireGuardLocalizationPreservesErrorAndAccessibilityFormats() {
    let sourceError = "Unable to open the WireGuard source."
    #expect(Localization.text(sourceError, language: "en") == sourceError)
    #expect(Localization.text(sourceError, language: "ru") == "Не удалось открыть исходную конфигурацию WireGuard.")
    #expect(String(format: Localization.text("Byte %lld", language: "ru"), Int64(3)) == "Байт 3")
    let removal = "AmneziaWG %@ does not use these settings: %@. Cancel to keep them."
    #expect(String(format: Localization.text(removal, language: "ru"), "2.0", "Jc") ==
            "AmneziaWG 2.0 не использует эти параметры: Jc. Отмените смену, чтобы сохранить их.")
}

@Test @MainActor func wireGuardFieldAndRejectionUseLocalizedLabels() throws {
    func ru(_ key: String) -> String { Localization.text(key, language: "ru") }
    let field = WireGuardEditor.fieldTitle("Interface", "Address")
    #expect(ru(field) == "Адреса туннеля")
    #expect(ru(WireGuardEditor.fieldTitle("Interface", "ListenPort")) == "Порт прослушивания")
    #expect(ru(WireGuardEditor.fieldTitle("Peer", "Endpoint")) == "Адрес сервера")
    #expect(ru(WireGuardEditor.fieldTitle("Peer", "AllowedIPs")) == "Разрешённые IP-префиксы")
    #expect(ru("Remove incompatible settings?") == "Удалить несовместимые параметры?")

    let decoder = JSONDecoder()
    func problem(_ code: String) throws -> WGProblem {
        try decoder.decode(WGProblem.self, from: Data(#"{"code":"\#(code)"}"#.utf8))
    }
    let allowedIPs = try problem("wireguard_allowed_ips_invalid")
    let unknown = try problem("unrecognized_core_code")
    #expect(ru(WireGuardEditor.rejectionMessage([allowedIPs])) == "Введите префиксы IPv4 или IPv6 через запятую.")
    #expect(ru(WireGuardEditor.rejectionMessage([unknown])) == "Ядро отклонило изменение.")
    #expect(ru(WireGuardEditor.rejectionMessage([])) == "Ядро отклонило изменение.")
    let override = WireGuardEditor.rejectionMessage([allowedIPs], failureMessage: "Core could not generate the client key pair.")
    #expect(ru(override) == "Ядро не смогло создать пару ключей клиента.")
}


@Test @MainActor func wireGuardRawProblemAndRevealLabelsUseLocalizedFieldNames() throws {
    let problem = try JSONDecoder().decode(WGProblem.self, from: Data(
        #"{"code":"value_required","section":"Interface","field":"Address"}"#.utf8
    ))
    func ru(_ key: String) -> String { Localization.text(key, language: "ru") }
    func en(_ key: String) -> String { Localization.text(key, language: "en") }
    #expect(WireGuardEditor.problemSummary(problem, translate: ru) ==
            "Адреса туннеля: Заполните обязательное поле.")
    #expect(WireGuardEditor.problemSummary(problem, translate: en) ==
            "Tunnel addresses: This value is required.")
    let headerProblem = try JSONDecoder().decode(WGProblem.self, from: Data(
        #"{"code":"wireguard_key_invalid","section":"Interface","field":"HeaderProtectionKey"}"#.utf8
    ))
    let headerKey = WireGuardEditor.fieldTitle("Interface", "HeaderProtectionKey")
    #expect(en(headerKey) == "Header protection key")
    #expect(ru(headerKey) == "Ключ защиты заголовка")
    #expect(WireGuardEditor.problemSummary(headerProblem, translate: ru) ==
            "Ключ защиты заголовка: " + ru("Enter a valid 32-byte key encoded in Base64."))
    #expect(String(format: ru("Show value for %@"), ru(headerKey)) ==
            "Показать значение поля «Ключ защиты заголовка»")
    #expect(String(format: ru("Hide value for %@"), ru(headerKey)) ==
            "Скрыть значение поля «Ключ защиты заголовка»")
    let key = WireGuardEditor.fieldTitle("Interface", "PrivateKey")
    #expect(String(format: ru("Show value for %@"), ru(key)) == "Показать значение поля «Закрытый ключ»")
    #expect(String(format: ru("Hide value for %@"), ru(key)) == "Скрыть значение поля «Закрытый ключ»")
}
