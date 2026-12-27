import BimeronModel
import Foundation
import Testing
@testable import BimeronApp
@testable import BimeronCoreCLI

@Test @MainActor
func standaloneExplicitWireGuardIsRejectedBeforePublication() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let input = directory.appending(path: "explicit.conf")
    let bytes = Data("""
    [Profile]
    Version = 1
    Name = Explicit WireGuard
    [AccessKey]
    Type = wireguard
    PrivateKey = fixture
    """.utf8)
    try bytes.write(to: input)
    let storage = directory.appending(path: "library")
    let library = ProfileLibrary(directory: storage)
    let settings = try IsolatedAppSettings()
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults)

    #expect(await !model.addInput(name: "", input: input.absoluteString))
    #expect(!FileManager.default.fileExists(atPath: storage.path))
    #expect(try Data(contentsOf: input) == bytes)
}

@Test(arguments: ["matching", "missing", "foreign", "extra-field"])
@MainActor
func materializedWireGuardPairReimportsOnlyWhenVerified(variant: String) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let id = UUID()
    let input = root.appending(path: "pair.conf")
    let companion = root.appending(path: id.uuidString + ".wg")
    let base = try ConfigDocument("[Profile]\nVersion = 1\nName = Fixture\n[Routing]\nDefault = direct\n")
    var fields = ["Type": "wireguard", "PrivateKey": "fixture", "PublicKey": "peer",
                  "Address": "192.0.2.2/32", "Endpoint": "192.0.2.1:51820", "AllowedIPs": "192.0.2.0/24"]
    if variant == "extra-field" { fields["PresharedKey"] = "extra" }
    let wrapper = try WireGuardPair.materialize(base, fields: fields, source: id)
    let wrapperBytes = Data(wrapper.text.utf8)
    let sourceBytes = Data("# original comment\r\n[Interface]\r\n[Peer]\r\n".utf8)
    try wrapperBytes.write(to: input)
    if variant != "missing" { try sourceBytes.write(to: companion) }

    let endpoint = variant == "foreign" ? "192.0.2.99:51820" : "192.0.2.1:51820"
    let script = root.appending(path: "fake-core")
    try """
    if [ "$1" = validate ]; then exit 0; fi
    request=$(/bin/cat)
    case "$request" in
      *capabilities*) echo '{"version":1,"capabilities":{"supported":true,"document_api":1,"protocols":["wireguard"]}}' ;;
      *inspect*) echo '{"version":1,"format":"wireguard","awg_version":"","problems":[],"allowed_ips":{"ipv4":"partial","ipv6":"none","coverage":"partial"},"fields":{"Interface/PrivateKey":"fixture","Interface/Address":"192.0.2.2/32","Peer/PublicKey":"peer","Peer/Endpoint":"\(endpoint)","Peer/AllowedIPs":"192.0.2.0/24"}}' ;;
      *) exit 1 ;;
    esac
    """.write(to: script, atomically: true, encoding: .utf8)

    let library = ProfileLibrary(directory: root.appending(path: "library"))
    let settings = try IsolatedAppSettings()
    let model = AppModel(library: library,
                         coreCLI: CoreCLI(testShellScript: script, timeout: .seconds(2)),
                         defaults: settings.defaults)
    #expect(await model.addInput(name: "", input: input.absoluteString) == (variant == "matching"))
    let saved = try await library.load().profiles
    #expect(saved.count == (variant == "matching" ? 1 : 0))
    if let profile = saved.first {
        let savedFile = await library.file(for: profile.id)
        let savedSource = try #require(try WireGuardPair.companion(for: profile.document, beside: savedFile))
        #expect(savedSource.lastPathComponent != companion.lastPathComponent)
        #expect(try Data(contentsOf: savedSource) == sourceBytes)
        #expect(profile.document.value("Routing", "Default") == "direct")
    }
    #expect(try Data(contentsOf: input) == wrapperBytes)
    if variant != "missing" { #expect(try Data(contentsOf: companion) == sourceBytes) }
}
