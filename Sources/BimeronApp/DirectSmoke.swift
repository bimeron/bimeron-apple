import BimeronModel
import Foundation
import SwiftUI

// Intercept the probe before SwiftUI constructs AppDelegate or opens the user library.
@main enum AppEntry {
    @MainActor static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        guard arguments.contains(where: { $0.hasPrefix("--direct-smoke") }) else {
            BimeronApp.main()
            return
        }
        guard arguments.count == 1, let mode = arguments.first,
              Bundle.main.bundleIdentifier == "com.noob-rp.bimeron.direct",
              Bundle.main.object(forInfoDictionaryKey: "RLUseSignedCore") as? Bool == true,
              Localization.text("Settings", language: "ru") != "Settings",
              Bundle.bimeronResources.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath().path
                == Bundle.main.resourceURL?.resolvingSymlinksInPath().path,
              MenuBarStatusIcon.image(for: .none).isValid,
              MenuBarStatusIcon.image(for: .connected).isValid
        else { exit(1) }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        if mode == "--direct-smoke-staging" {
            print("resources \(arch)")
            exit(0)
        }
        guard mode == "--direct-smoke" else { exit(1) }
        Task {
            do {
                try DistributionCore.validate(in: Bundle.main.bundleURL)
            } catch {
                print("rejected \(arch)")
                exit(2)
            }
            do {
                try await checkOffline()
                print("admitted \(arch)")
                exit(0)
            } catch {
                exit(1)
            }
        }
        dispatchMain()
    }

    private static func checkOffline() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalXrayStore(directory: directory)
        let fixture = #"[{"remarks":"Offline","dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}]"#
        var source = try LocalXraySource(origin: .text, bytes: Data(fixture.utf8), inspect: LocalXrayCatalog.inspect)
        try source.select(0) { _ in }
        let snapshot = try await store.save(name: "Offline", source: source)
        try await LocalXrayAdmission.checkBundled(snapshot, in: store)
    }
}
