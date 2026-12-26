import AppKit
import BimeronModel
import SwiftUI
import Testing
@testable import BimeronApp

@Test @MainActor func routingRowSaveHandlerReopensPersistedRuleAndRendersIt() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = ProfileLibrary(directory: directory)
    var source = try ConfigDocument.new(name: "Routing fixture", key: "socks5://example.org:1080")
    source.addRule()
    let original = try await library.add(source)
    var draft = RoutingRowDraft(original: original.document,
                               rule: RoutingRule(id: 1, type: "CIDR", destination: "192.0.2.1/33"),
                               isNew: true)
    #expect(draft.validatedRule(wireGuard: false) == nil)
    draft.rule.destination = "192.0.2.1"
    draft.rule.action = "block"
    let preview = try #require(draft.validatedRule(wireGuard: false))
    #expect(preview.destination == "192.0.2.1/32")
    #expect((try await library.load()).profiles.first?.document.rules.count == 1)

    var edited = original
    try #require(draft.apply(preview, to: &edited.document))
    try await library.update(edited)
    let reopenedLibrary = ProfileLibrary(directory: directory)
    let reopened = try #require((try await reopenedLibrary.load()).profiles.first)
    #expect(reopened.document.rules == original.document.rules + [preview])
    #expect(!draft.apply(preview, to: &edited.document))

    let persistedRow = try #require(reopened.document.rules.last)
    try await captureRoutingFixture(
        RoutingRowEditor(draft: RoutingRowDraft(original: reopened.document, rule: persistedRow),
                         wireGuard: false, catalog: { _ in [] }, installed: { _ in nil },
                         t: { Localization.text($0, language: "en") },
                         save: { _ in Issue.record("Rendering must not save a routing rule") }),
        number: 155, size: NSSize(width: 470, height: 280), suffix: "-reopened-row"
    )
}

@Test func wireGuardRoutingSaveHandlerRejectsActiveImportedGeoMatcher() throws {
    let original = try ConfigDocument("[Routing]\nDefault = proxy\n[Rule]\nGeoSite = github\nAction = block")
    var draft = RoutingRowDraft(original: original, rule: try #require(original.rules.first))
    #expect(draft.validatedRule(wireGuard: true) == nil)
    draft.rule.enabled = false
    let row = try #require(draft.validatedRule(wireGuard: true))
    var edited = original
    try #require(draft.apply(row, to: &edited))
    let reopened = try ConfigDocument(edited.text)
    #expect(reopened.rules == [row])
    #expect(reopened.rules.first?.destination == "github")
}

@Test func routingPeerPrefixPresentationSeparatesUnsetEmptyInvalidAndCoverage() {
    #expect(RoutingPeerPrefixes(nil) == .unset)
    #expect(RoutingPeerPrefixes(" \t") == .empty)
    #expect(RoutingPeerPrefixes("::/129") == .invalid)
    #expect(!RoutingPeerPrefixes("0.0.0.0/0").hasBothDefaultRoutes)
    #expect(RoutingPeerPrefixes("::/0, 0.0.0.0/0").hasBothDefaultRoutes)
    let expanded = RoutingPeerPrefixes("0.0.0.0/0, 0:0:0:0:0:0:0:0/0")
    #expect(expanded.hasBothDefaultRoutes)
    #expect(expanded.values.last == "0:0:0:0:0:0:0:0/0")
    #expect(!RoutingPeerPrefixes("0.0.0.0/0, 0:0:0:0:0:0:0:0/1").hasBothDefaultRoutes)
    let list = (1...18).map { "192.0.2.\($0)/32" }
    #expect(RoutingPeerPrefixes(list.joined(separator: ", ")).values == list)
}


@Test func routingTypeAndActionPickerHandlersApplySelectedValues() throws {
    let source = try ConfigDocument("[Rule]\nDomain = example.org\nAction = proxy")
    var draft = RoutingRowDraft(original: source, rule: try #require(source.rules.first))
    draft.selectType("GeoSite", wireGuard: true)
    #expect(draft.rule.type == "Domain")
    #expect(draft.rule.destination == "example.org")
    draft.selectType("CIDR", wireGuard: true)
    #expect(draft.rule.type == "CIDR")
    #expect(draft.rule.destination.isEmpty)
    #expect(draft.validatedRule(wireGuard: true) == nil)
    draft.rule.destination = "192.0.2.1"
    draft.selectAction("block")
    draft.selectAction("unknown")
    let candidate = try #require(draft.validatedRule(wireGuard: true))
    var edited = source
    try #require(draft.apply(candidate, to: &edited))
    let reopened = try ConfigDocument(edited.text)
    #expect(reopened.rules.first?.action == "block")
    #expect(reopened.rules.first?.destination == "192.0.2.1/32")
}

@Test func routingSaveHandlerPreservesAmbiguousRawRules() throws {
    let source = "[Routing]\nDefault = proxy\n[Rule]\nDomain = example.org\nCIDR = 192.0.2.0/24\nAction = block"
    var document = try ConfigDocument(source)
    #expect(document.formEditingIssue == "Unsupported routing rules require Raw editing")
    let draft = RoutingRowDraft(original: document, rule: RoutingRule(id: 1), isNew: true)
    let candidate = try #require(draft.validatedRule(wireGuard: false))
    #expect(!draft.apply(candidate, to: &document))
    document.insertLANBypass()
    #expect(document.text == source)
}

@Test(arguments: [false, true])
func routingPickerChoicesPersistAndReopenForProfileKind(wireGuard: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = ProfileLibrary(directory: directory)
    let choices = RoutingMatcherChoice.allCases
    let actions = RouteAction.allCases
    #expect(choices.map(\.rawValue) == ["CIDR", "Domain", "GeoIP", "GeoSite"])
    #expect(actions.map(\.rawValue) == ["proxy", "direct", "block"])
    let available = choices.filter { $0.isAvailable(wireGuard: wireGuard) }
    #expect(available.map(\.rawValue) == (wireGuard ? ["CIDR", "Domain"] : ["CIDR", "Domain", "GeoIP", "GeoSite"]))

    let peer = Data("# synthetic companion\n[Interface]\n".utf8)
    let fields = ["Type": "wireguard", "PrivateKey": "fixture", "AllowedIPs": "192.0.2.0/24"]
    let original: StoredProfile
    if wireGuard {
        let wrapper = try ConfigDocument("[Profile]\nVersion = 1\nName = Fixture\n[Routing]\nDefault = proxy\n")
        original = try await library.saveWireGuard(wrapper, source: peer, fields: fields, orderWarning: { _ in }) { _ in }
    } else {
        original = try await library.add(ConfigDocument.new(name: "Fixture", key: "socks5://example.org:1080"))
    }

    var edited = original
    var expected = [RoutingRule]()
    for choice in choices {
        for action in actions {
            var draft = RoutingRowDraft(original: edited.document,
                                        rule: RoutingRule(id: expected.count), isNew: true)
            draft.selectType(choice.rawValue, wireGuard: wireGuard)
            guard available.contains(choice) else {
                #expect(draft.rule.type == "Domain")
                #expect(draft.rule.destination == "example.com")
                continue
            }
            switch choice {
            case .cidr: draft.rule.destination = "192.0.2.1"
            case .domain: draft.rule.destination = "example.org"
            case .geoIP: draft.rule.destination = "ca"
            case .geoSite: draft.rule.destination = "github"
            }
            draft.selectAction(action.rawValue)
            let row = try #require(draft.validatedRule(wireGuard: wireGuard))
            #expect(row.type == choice.rawValue)
            #expect(row.action == action.rawValue)
            try #require(draft.apply(row, to: &edited.document))
            expected.append(row)
        }
    }

    if wireGuard {
        _ = try await library.saveWireGuard(edited.document, source: peer, fields: fields, original: original,
                                            expectedSource: peer, orderWarning: { _ in }) { _ in }
    } else {
        try await library.update(edited, expectedOriginal: Data(original.document.text.utf8)) { _ in }
    }
    let reopenedLibrary = ProfileLibrary(directory: directory)
    let snapshot = try await reopenedLibrary.load()
    let reopened = try #require(snapshot.profiles.first { $0.id == original.id })
    #expect(reopened.document.rules == expected)
    #expect(reopened.document.isWireGuard == wireGuard)
    if wireGuard {
        let file = await reopenedLibrary.file(for: reopened.id)
        let companion = try #require(try WireGuardPair.companion(for: reopened.document, beside: file))
        #expect(try WireGuardPair.read(companion) == peer)
    }
}
