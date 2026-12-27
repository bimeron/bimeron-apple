import BimeronCoreCLI
import BimeronModel
import CryptoKit
import Foundation
import Testing
@testable import BimeronApp

@Test(arguments: ["accepted", "wrong-digest", "changed-selection", "changed-executable", "same-bytes-new-file"])
func localXrayAdmissionBindsExecutableAndSelectionAtFixtureIPC(_ scenario: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let staging = directory.appending(path: "staging")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
    let executable = directory.appending(path: "synthetic-core")
    let executableBytes = Data("synthetic executable; fixture never runs it".utf8)
    try executableBytes.write(to: executable)
    let expectedDigest = SHA256.hash(data: executableBytes).map { String(format: "%02x", $0) }.joined()
    let entry = #"{"remarks":"Neighbor","dns":{"servers":["https://fixture.invalid/dns-query"]},"outbounds":[{"protocol":"freedom"}]}"#
    let selected = entry.replacingOccurrences(of: "Neighbor", with: "Chosen")
    let bytes = Data("[\(entry),null,\(selected)]".utf8)
    var source = try LocalXraySource(origin: .text, bytes: bytes, inspect: LocalXrayCatalog.inspect)
    try source.select(2) { _ in }
    let snapshot = try await store.save(name: "Private label", source: source)
    let selection = try #require(source.selection)
    let expectedEnvelope = try LocalXrayCatalog.selectedEnvelope(for: source, selection: selection, currentBytes: bytes)
    let run: @Sendable () async throws -> Void = {
        try await LocalXrayAdmission.check(snapshot, in: store, executable: executable,
            expectedDigest: scenario == "wrong-digest" ? String(repeating: "0", count: 64) : expectedDigest,
            stagingParent: staging,
            admit: { path, envelope, verify in
                try verify()
                #expect(scenario != "wrong-digest")
                #expect(path != executable)
                #expect(try Data(contentsOf: path) == executableBytes)
                #expect(envelope == expectedEnvelope)
                if scenario == "changed-selection" {
                    _ = try await store.select(0, in: snapshot)
                } else if scenario == "changed-executable" {
                    try Data("replacement".utf8).write(to: path, options: .atomic)
                } else if scenario == "same-bytes-new-file" {
                    try executableBytes.write(to: path, options: .atomic)
                }
                return .ok
            }, fixtureIPC: { envelope in
                #expect(scenario == "accepted")
                #expect(envelope == expectedEnvelope)
                let wire = String(decoding: envelope, as: UTF8.self)
                #expect(wire.contains("Chosen"))
                #expect(!wire.contains("Neighbor"))
                #expect(!wire.contains("Private label"))
            })
    }
    switch scenario {
    case "accepted": try await run()
    case "changed-selection":
        await #expect(throws: LocalXraySource.Failure.stale) { try await run() }
    default:
        await #expect(throws: XrayAdmissionError.unavailable) { try await run() }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
}

private let fixturePath = "BIMERON_TEST_XRAY_CLI_PATH"
private let fixtureDigest = "BIMERON_TEST_XRAY_CLI_SHA256"

@Test(.enabled(if: ProcessInfo.processInfo.environment[fixturePath] != nil
              || ProcessInfo.processInfo.environment[fixtureDigest] != nil))
func localXrayBundledCLIAdmitsSyntheticRecord() async throws {
    let path = try #require(ProcessInfo.processInfo.environment[fixturePath])
    let digest = try #require(ProcessInfo.processInfo.environment[fixtureDigest])
    try #require(path.hasPrefix("/"))
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalXrayStore(directory: directory)
    let staging = directory.appending(path: "staging")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
    let entry = #"{"dns":{"servers":["https://example.test/query"]},"outbounds":[{"protocol":"blackhole","tag":"private fixture"}]}"#
    let source = try LocalXraySource(origin: .text, bytes: Data(entry.utf8), inspect: LocalXrayCatalog.inspect)
    let snapshot = try await store.save(name: "Offline fixture", source: source)
    try await LocalXrayAdmission.check(snapshot, in: store, executable: URL(fileURLWithPath: path),
        expectedDigest: digest, stagingParent: staging, admit: LocalXrayAdmission.admitOffline, fixtureIPC: { envelope in
            let record = try #require(JSONSerialization.jsonObject(with: envelope) as? [String: Any])
            #expect(record["kind"] as? String == "XRAY_JSON")
            #expect(record["config"] is [String: Any])
        })
    #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
}

@Test func localXrayRejectsUnsignedDistributionCore() throws {
    let app = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".app")
    defer { try? FileManager.default.removeItem(at: app) }
    let contents = app.appending(path: "Contents")
    for folder in ["MacOS", "_CodeSignature"] {
        try FileManager.default.createDirectory(at: contents.appending(path: folder), withIntermediateDirectories: true)
    }
    try Data("fixture".utf8).write(to: contents.appending(path: "MacOS/bimeron-core"))
    try Data().write(to: contents.appending(path: "_CodeSignature/CodeResources"))
    #expect(throws: XrayAdmissionError.unavailable) { try DistributionCore.validate(in: app) }
}

@Test func directCoreRequiresBothSealedManifestAndWholeFileDigest() throws {
    let digest = String(repeating: "a", count: 64)
    let manifest = Data("""
        {"sha256":"\(digest)","detach_sha256":"","revision":"","production_shipping":false,
         "provenance":"local-development-untrusted","version":"0.6.0-dev"}
        """.utf8)
    let seal = Data(SHA256.hash(data: manifest))
    try DistributionCore.checkManifest(manifest, sealedHash: seal, coreDigest: digest)
    #expect(throws: XrayAdmissionError.unavailable) {
        try DistributionCore.checkManifest(manifest, sealedHash: seal, coreDigest: String(repeating: "b", count: 64))
    }
    #expect(throws: XrayAdmissionError.unavailable) {
        try DistributionCore.checkManifest(manifest + Data(" ".utf8), sealedHash: seal, coreDigest: digest)
    }
    let invalid = Data("{}".utf8)
    #expect(throws: XrayAdmissionError.unavailable) {
        try DistributionCore.checkManifest(invalid, sealedHash: Data(SHA256.hash(data: invalid)), coreDigest: digest)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BIMERON_TEST_SIGNED_APP"] != nil))
func localXrayChecksResignedDistributionCore() throws {
    let path = try #require(ProcessInfo.processInfo.environment["BIMERON_TEST_SIGNED_APP"])
    let app = URL(fileURLWithPath: path)
    let direct = Bundle(url: app)?.bundleIdentifier == "com.noob-rp.bimeron.direct"
    try DistributionCore.validate(in: app, direct: direct)
    let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".app")
    defer { try? FileManager.default.removeItem(at: copy) }
    try FileManager.default.copyItem(at: app, to: copy)
    let cli = copy.appending(path: "Contents/MacOS/bimeron-core")
    if direct {
        let manifest = copy.appending(path: "Contents/Resources/CoreInstall/manifest.json")
        let data = try Data(contentsOf: manifest)
        try (data + Data(" ".utf8)).write(to: manifest)
        #expect(throws: XrayAdmissionError.unavailable) { try DistributionCore.validate(in: copy, direct: true) }
        try data.write(to: manifest)
        try DistributionCore.validate(in: copy, direct: true)
    }
    let original = try Data(contentsOf: cli)
    if direct, original.starts(with: [0xca, 0xfe, 0xba, 0xbe]) {
        // The arm64 slice retains its valid signature and the original nested cdhash.
        let thin = Process()
        thin.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
        thin.arguments = [cli.path, "-thin", "arm64", "-output", cli.path]
        try thin.run()
        thin.waitUntilExit()
        try #require(thin.terminationStatus == 0)
        #expect(throws: XrayAdmissionError.unavailable) { try DistributionCore.validate(in: copy, direct: true) }
    }
    var modified = original
    modified[modified.count / 2] ^= 1
    try modified.write(to: cli)
    #expect(throws: XrayAdmissionError.unavailable) { try DistributionCore.validate(in: copy, direct: direct) }
    try FileManager.default.removeItem(at: cli)
    try FileManager.default.copyItem(at: copy.appending(path: "Contents/MacOS/bimeron-detach"), to: cli)
    #expect(throws: XrayAdmissionError.unavailable) { try DistributionCore.validate(in: copy, direct: direct) }
}
