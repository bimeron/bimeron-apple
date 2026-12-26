import Testing
@testable import BimeronModel

private let ordered = """
[Routing]
Default = proxy
# [Rule]
# Domain = hidden.example
# Action = direct
# # keep this comment
[Rule]
CIDR = 192.0.2.0/24
Action = block
[Rule]
CIDR = 192.0.2.1/32
Action = direct
"""

@Test func orderedRoutingRoundTrip() throws {
    let saved = try ConfigDocument(ordered)
    var draft = saved
    #expect(try draft.routeAction(scope: .inside) { _ in true } == .block)
    draft.moveRule(2, by: -1)
    let reopened = try ConfigDocument(draft.text)
    #expect(try reopened.routeAction(scope: .inside) { _ in true } == .direct)
    #expect(try reopened.routeAction(scope: .inside) { _ in false } == .proxy)
    #expect(reopened.rules.map(\.destination) == ["hidden.example", "192.0.2.1/32", "192.0.2.0/24"])
    #expect(reopened.text.contains("# # keep this comment"))
    draft.insertLANBypass()
    #expect(draft.rules.first?.action == "direct")
    #expect(draft.rules.dropFirst().map(\.destination) == reopened.rules.map(\.destination))
    #expect(saved.text == ordered)
}

@Test func allowedIPsDecisionMatrix() throws {
    for (mode, outside, v6, explicitBlock) in [
        (AllowedIPsMode.direct, RouteAction.direct, RouteAction.block, RouteAction.block),
        (.block, .block, .block, .block),
        (.ignore, .proxy, .proxy, .block),
        (.only, .direct, .block, .proxy)
    ] {
        var draft = try ConfigDocument(ordered)
        draft.setAllowedIPsMode(mode)
        let doc = try ConfigDocument(draft.text)
        #expect(doc.rules == draft.rules)
        #expect(try doc.routeAction(scope: .inside) { _ in false } == .proxy)
        #expect(try doc.routeAction(scope: .outside) { _ in false } == outside)
        #expect(try doc.routeAction(scope: .outsideIPv6WithIPv4OnlyCoverage) { _ in false } == v6)
        #expect(try doc.routeAction(scope: .inside) { _ in true } == explicitBlock)
        #expect(try doc.routeAction(scope: .inside, ipv6DisabledForDestination: true) { _ in true } == .block)
        if mode == .only {
            #expect(try doc.routeAction(scope: .outside) { _ in Issue.record("Ignored rule evaluated"); return true } == .direct)
        } else {
            #expect(try doc.routeAction(scope: .outsideIPv6WithIPv4OnlyCoverage) { $0.id == 2 } == .direct)
        }
    }
}

@Test func invalidModeDoesNotFallBackToDirect() throws {
    let doc = try ConfigDocument("[Routing]\nAllowedIPsMode = typo")
    #expect(throws: ProfileError.invalid("AllowedIPsMode")) { try doc.allowedIPsMode() }
}

@Test func editedIPLists() throws {
    #expect(try RoutingRule.editedPrefixes("192.0.2.1, ::1, ::/0, 0.0.0.0/0") == "192.0.2.1/32, ::1/128, ::/0, 0.0.0.0/0")
    for invalid in ["", " ", "192.0.2.1/33", "::/129", "::/-1", "::/+1", "::/", "::/0,", ":://0", "invalid", "::\0x"] {
        #expect(throws: ProfileError.invalid("CIDR")) { try RoutingRule.editedPrefixes(invalid) }
    }
}

@Test func domainEditKeepsAdjacentRows() throws {
    var doc = try ConfigDocument(ordered)
    var row = doc.rules[1]
    row.type = "Domain"
    row.destination = "Example.org"
    row.destination = try row.validatedDestination()
    doc.updateRule(row)
    let reopened = try ConfigDocument(doc.text)
    #expect(reopened.formEditingIssue == nil)
    #expect(reopened.rules[1] == row)
    #expect(reopened.text == ordered.replacingOccurrences(of: "CIDR = 192.0.2.0/24", with: "Domain = Example.org"))
    for invalid in ["", ".", "*.example", "https://example.org", "example.org:443", "two domains"] {
        row.destination = invalid
        #expect(throws: ProfileError.invalid("Domain")) { try row.validatedDestination() }
    }
}

@Test func longAllowedIPsListPreservesOrder() throws {
    let list = (1...18).map { "192.0.2.\($0)/32" }.joined(separator: ", ")
    #expect(try RoutingRule.editedPrefixes(list) == list)
}

@Test func routingFixtureBenchmark() throws {
    let source = "[Routing]\nDefault = block\n" + String(repeating: "[Rule]\nDomain = example.org\nAction = proxy\n", count: 100)
    let doc = try ConfigDocument(source)
    let elapsed = try ContinuousClock().measure {
        let result = try doc.routeAction(scope: .inside) { $0.id == 99 }
        #expect(result == .proxy)
    }
    print("100-rule last match, debug fixture: \(elapsed)")
    var draft = doc
    let insertion = ContinuousClock().measure { draft.insertLANBypass() }
    #expect(draft.rules.count == 101)
    print("100-rule LAN insertion: \(insertion)")
}

@Test func rejectControlCharactersBeforeReopening() throws {
    for scalar in ["\0", "\u{1}", "\u{7f}", "\u{85}", "\u{200b}", "\n", "\t"] {
        for type in ["Domain", "CIDR", "GeoIP", "GeoSite"] {
            var doc = try ConfigDocument(ordered)
            let row = RoutingRule(id: 1, type: type, destination: scalar + (type == "CIDR" ? "::1" : "example.org"))
            #expect(throws: ProfileError.invalid(type)) { try row.validatedDestination() }
            if (try? row.validatedDestination()) != nil { doc.updateRule(row) }
            #expect(try ConfigDocument(doc.text).text == ordered)
        }
    }
}

@Test func missingScopeNeverPreviewsDirect() throws {
    let doc = try ConfigDocument(ordered)
    #expect(try doc.routeAction(scope: nil, ipv6DisabledForDestination: true) { _ in
        Issue.record("IPv6 block must skip routing rules")
        return true
    } == .block)
    #expect(throws: ProfileError.missing("AllowedIPs")) {
        try doc.routeAction(scope: nil) { _ in true }
    }
}

@Test func geoMatcherAndLANInsertion() throws {
    var doc = try ConfigDocument(ordered)
    doc.updateRule(RoutingRule(id: 1, type: "GeoIP", destination: "ca, us"))
    doc.updateRule(RoutingRule(id: 2, type: "GeoSite", destination: "github"))
    let before = doc.text
    doc.insertLANBypass()
    let reopened = try ConfigDocument(doc.text)
    #expect(reopened.formEditingIssue == nil)
    #expect(reopened.rules.map(\.type) == ["CIDR", "Domain", "GeoIP", "GeoSite"])
    #expect(reopened.text.hasSuffix(String(before.dropFirst("[Routing]\nDefault = proxy\n".count))))
    var ambiguous = try ConfigDocument(before + "\nDomain = example.org")
    let original = ambiguous.text
    ambiguous.insertLANBypass()
    #expect(ambiguous.text == original)
}

@Test func lanBypassControlRequiresEnabledLeadingRule() throws {
    var document = try ConfigDocument(ordered)
    #expect(!document.startsWithLANBypass)
    document.insertLANBypass()
    let reopened = try ConfigDocument(document.text)
    #expect(reopened.startsWithLANBypass)
    document.moveRule(0, by: 1)
    #expect(!document.startsWithLANBypass)
    var disabled = reopened
    var first = try #require(disabled.rules.first)
    first.enabled = false
    disabled.updateRule(first)
    #expect(!disabled.startsWithLANBypass)
}

@Test func defaultActionEditSurvivesReopeningAndLeavesMatchesInOrder() throws {
    let saved = try ConfigDocument(ordered)
    var draft = saved
    draft.set("Routing", "Default", "direct")
    let reopened = try ConfigDocument(draft.text)
    #expect(reopened.rules == saved.rules)
    #expect(try reopened.routeAction(scope: .inside) { _ in false } == .direct)
    #expect(try reopened.routeAction(scope: .inside) { _ in true } == .block)
    #expect(saved.value("Routing", "Default") == "proxy")
}

@Test func lanBypassRecognitionIgnoresPrefixOrderWithoutRewritingSource() throws {
    let source = "[Rule]\nCIDR = FC00::/7, 192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12\nAction = direct"
    let document = try ConfigDocument(source)
    #expect(document.startsWithLANBypass)
    #expect(document.text == source)
    let broader = try ConfigDocument(source.replacingOccurrences(of: "FC00::/7", with: "::/0"))
    #expect(!broader.startsWithLANBypass)
}

@Test func wireGuardAllowsRepairingImportedGeoRules() {
    for type in ["CIDR", "Domain", "GeoIP", "GeoSite"] {
        var rule = RoutingRule(id: 0, type: type)
        #expect(rule.isSupported(wireGuard: false))
        #expect(rule.isSupported(wireGuard: true) == (type == "CIDR" || type == "Domain"))
        rule.enabled = false
        #expect(rule.isSupported(wireGuard: true))
    }
}

@Test func lanBypassRecognitionAcceptsExpandedIPv6WithoutRewritingSource() throws {
    let source = "[Rule]\nCIDR = 10.0.0.0/8, FC00:0000:0000:0000:0000:0000:0000:0000/7, 172.16.0.0/12, 192.168.0.0/16\nAction = direct"
    let document = try ConfigDocument(source)
    #expect(document.startsWithLANBypass)
    #expect(document.text == source)
    let narrower = try ConfigDocument(source.replacingOccurrences(of: "/7,", with: "/8,"))
    #expect(!narrower.startsWithLANBypass)
}
