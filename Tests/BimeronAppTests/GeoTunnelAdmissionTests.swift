import BimeronModel
import Foundation
import Testing
@testable import BimeronApp

@Test(arguments: ["active", "disabled", "ambiguous", "commentedHeader"])
@MainActor
func packetTunnelGeoRulesFailBeforeStoppingTheActiveSession(_ scenario: String) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let settings = try IsolatedAppSettings()
    let library = ProfileLibrary(directory: root)
    let fixture = TunnelFixture()
    let model = AppModel(library: library, coreCLI: nil, defaults: settings.defaults,
                         vpn: fixture, now: { fixture.clock })
    let original = try ConfigDocument.new(name: "Fixture", key: "ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388")
    let active = try await library.add(original)
    var candidate = original
    let ambiguous = scenario == "ambiguous" || scenario == "commentedHeader"
    if ambiguous {
        let marker = scenario == "commentedHeader" ? "# [Rule]\n" : ""
        candidate = try ConfigDocument(original.text + "\n[Rule]\nDomain = example.org\n"
                                       + marker + "GeoIP = zz\nAction = direct\n")
        #expect(candidate.rules.first?.type == "Domain")
    } else {
        candidate.addRule()
        candidate.updateRule(RoutingRule(id: 0, enabled: scenario == "active", type: "GeoIP", destination: "zz"))
    }
    let replacement = try await library.add(candidate)
    await model.load()
    fixture.activeProfileID = active.id
    fixture.profileOwnership = .init(libraryID: active.id, identity: try #require(fixture.identity))
    model.performVPNAction(for: replacement.id)
    await model.vpnCommand?.value
    if scenario != "disabled" {
        #expect(fixture.calls.isEmpty)
        #expect(fixture.activeProfileID == active.id)
        let key = ambiguous ? "Unsupported routing rules require Raw editing"
            : "GeoData rules require database access by the tunnel extension."
        #expect(model.commandErrorKey == key)
    } else {
        #expect(fixture.calls == ["stop", "start"])
    }
}
