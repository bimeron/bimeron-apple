import Foundation
import Testing
@testable import BimeronApp

@Test func aboutReadsOnlyPacketTunnelCoreMetadata() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = AboutVersions(info: [:], resources: root)
    #expect(missing.app == nil)
    #expect(missing.provider == nil)
    for (directory, version) in [("CoreInstall", "cli-dev"), ("PacketTunnelCore", "provider-dev")] {
        let folder = root.appending(path: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(["version": version, "revision": String(repeating: "a", count: 40)])
        try data.write(to: folder.appending(path: "manifest.json"))
    }
    let versions = AboutVersions(info: ["CFBundleShortVersionString": "5.2", "CFBundleVersion": "91"], resources: root)
    #expect(versions.app == "5.2 (91)")
    #expect(versions.provider == "provider-dev (aaaaaaaa)")
    for invalid in [[:], ["revision": String(repeating: "a", count: 40)], ["version": "dev", "revision": "HEAD"]] {
        try JSONEncoder().encode(invalid).write(to: root.appending(path: "PacketTunnelCore/manifest.json"))
        #expect(AboutVersions(info: [:], resources: root).provider == nil)
    }
}

@Test func aboutDatabaseAttributionNamesCountriesAndSitesInBothLanguages() {
    #expect(Localization.text("Country and site databases:", language: "en") == "Country and site databases:")
    #expect(Localization.text("Country and site databases:", language: "ru") == "Базы стран и сайтов:")
}

@Test(arguments: ["0.6.0-dev", "0.6.1"])
func aboutKeepsThePackagedProviderVersionWhenTheReviewedTagAdvances(version: String) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "PacketTunnelCore")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(["version": version, "revision": CoreSource.revision])
        .write(to: folder.appending(path: "manifest.json"))
    #expect(CoreSource.tag == "v0.6.1")
    #expect(CoreSource.tagRevision == CoreSource.revision)
    #expect(AboutVersions(info: [:], resources: root).provider == "\(version) (45ec5fbe)")
}
