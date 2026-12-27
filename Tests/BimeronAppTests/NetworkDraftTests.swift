import Foundation
import BimeronModel
import Testing
@testable import BimeronApp

private let fixture = """
[Interface]
Mode = vpn
Name = Logical
MTU = 1420
IPv6 = disable
Listen = 127.0.0.1:1080
KillSwitch = true
[AccessKey]
Type = socks5
Server = remote.example
"""

@Test func networkPreservesImportedFields() throws {
    let source = try ConfigDocument(fixture)
    var draft = NetworkDraft(source)
    #expect(try draft.documents().profile.text == fixture)
    #expect(draft.launchBlocker() == .protection)
    draft.mtu = "1500"
    draft.ipv6 = "enable"
    let output = try draft.documents().profile
    #expect(output.text == fixture.replacing("1420", with: "1500").replacing("disable", with: "enable"))
    let proxy = try ConfigDocument(fixture.replacing("vpn", with: "proxy"))
    draft = NetworkDraft(proxy)
    draft.name = "Ignored"
    #expect(draft.launchBlocker() == .mode)
    #expect(try draft.documents().profile == proxy)
}

@Test func networkBoundaries() throws {
    var draft = NetworkDraft(try ConfigDocument("[Interface]\n"))
    for mtu in ["1279", "1501", "-1", "14x0"] {
        draft.mtu = mtu
        #expect(draft.error == .mtu)
    }
    draft.mtu = "1280"
    draft.addresses = ["1.1.1.1", "8.8.8.8", "9.9.9.9", "1.0.0.1"]
    #expect(draft.error == nil)
    draft.addresses.append("8.8.4.4")
    #expect(draft.error == .dns(4))
    for value in ["1.1.1.1", "127.0.0.1", "::1", "999", "224.1.1.1", "1.2.3.4\0bad"] {
        draft.addresses = ["1.1.1.1", value]
        #expect(draft.error == .dns(1))
    }
    draft.addresses = []
    #expect(try draft.documents().profile.value("Interface", "DNS") == nil)
}

@Test func networkWireGuardSource() throws {
    let profile = try ConfigDocument(fixture)
    let fields = ["Interface/MTU": "1700", "Interface/DNS": "8.8.8.8", "Peer/AllowedIPs": "0.0.0.0/0"]
    var draft = NetworkDraft(profile, wireGuardFields: fields)
    #expect(draft.mtu == "1700")
    #expect(draft.addresses == ["8.8.8.8"])
    #expect(try draft.wireGuardEdits().isEmpty)
    draft.mtu = "1600"
    draft.addresses = []
    let output = try draft.documents()
    #expect(output.profile == profile)
    let edits = try draft.wireGuardEdits()
    #expect(edits.map(\.key) == ["MTU", "DNS"])
    #expect(edits.map(\.value) == ["1600", ""])
    #expect(edits.allSatisfy { $0.section == "Interface" })
}

@Test func networkDoHOrderAndErrors() throws {
    var draft = NetworkDraft(try ConfigDocument("[Interface]\nIPv6 = disable\n"))
    draft.encrypted = true
    #expect(draft.error == .server(0))
    draft.servers = NetworkDraft.Server.presets.map { $0.1 }
    draft.servers.swapAt(0, 1)
    draft.servers.removeLast()
    #expect(draft.launchBlocker() == .unsupportedDoH)
    let output = try draft.documents().profile
    #expect(output.value("Interface", "DoHBootstrap") == "8.8.8.8|8.8.4.4,1.1.1.1|1.0.0.1")
    #expect(try NetworkDraft(output).documents().profile == output)
    for url in ["http://a/b", "https://a", "https://x@y/p", "https://a/b?", "https://a/b#f",
                "https://a/b,c", "https://a/b|c", "https://1.1.1.1/dns", "https://DNS.Google:443/dns-query"] {
        draft.servers[1].url = url
        #expect(draft.error == .server(1))
    }
    draft.servers[1].url = "https://example.org/query"
    for ips in ["", "999", "1.1.1.1,1.1.1.1", "2001:db8::1", "1.1.1.1,2.2.2.2,3.3.3.3,4.4.4.4,5.5.5.5"] {
        draft.servers[1].bootstrap = ips
        #expect(draft.error == .bootstrap(1))
    }
}

@Test func networkProbePriorityAndResults() throws {
    var draft = NetworkDraft(try ConfigDocument("[Interface]\n"))
    draft.probeMode = .custom
    draft.probes = (1...8).map { "https://example.org/\($0)" }
    #expect(draft.launchBlocker() == .unsupportedProbes)
    #expect(draft.launchBlocker(supportsProbes: true) == nil)
    draft.probes.append("https://example.org/9")
    #expect(draft.error == .probe(8))
    draft.probeMode = .disabled
    #expect(draft.error == nil)
    let results: [NetworkDraft.ProbeResult] = [.timeout, .outsideAllowedIPs, .dnsFailure,
        .response(status: 204, redirected: true), .response(status: 200, redirected: false),
        .response(status: 204, redirected: false)]
    #expect(results.firstIndex(where: { $0.reachable }) == 5)
}

@Test func networkRequiresWireGuardScope() throws {
    let fields = ["Interface/DNS": "8.8.8.8"]
    var draft = NetworkDraft(try ConfigDocument("[Interface]\n"), wireGuardFields: fields)
    #expect(draft.launchBlocker() == .unknownScope)
    #expect(draft.launchBlocker(allowedIP: { _ in false }) == .outsideScope(.dns(0)))
    draft.encrypted = true
    draft.servers = [NetworkDraft.Server.presets[0].1]
    #expect(draft.launchBlocker(supportsDoH: true, allowedIP: { $0 == "1.1.1.1" }) == .outsideScope(.bootstrap(0)))
    #expect(draft.launchBlocker(supportsDoH: true, allowedIP: { _ in true }) == nil)
}

@Test func networkFullDraftBenchmark() throws {
    var draft = NetworkDraft(try ConfigDocument("[Interface]\n"))
    draft.encrypted = true
    draft.servers = (1...4).map { .init(url: "https://dns.example/\($0)", bootstrap: "1.1.1.1,2.2.2.2,3.3.3.3,4.4.4.4") }
    draft.probeMode = .custom
    draft.probes = (1...8).map { "https://example.org/\($0)" }
    let duration = try ContinuousClock().measure {
        for _ in 0..<100 {
            let output = try draft.documents()
            #expect(output.probes == draft.probes)
        }
    }
    print("100 full network draft validations and exports took \(duration)")
    draft.servers.append(.init())
    #expect(draft.error == .server(4))
}

@Test func networkRestoresProbeDraftAndValidatesDNSWithDoH() throws {
    let source = try ConfigDocument("[Interface]\nDNS = 999\n")
    var draft = NetworkDraft(source)
    draft.encrypted = true
    draft.servers = [NetworkDraft.Server.presets[0].1]
    #expect(draft.error == .dns(0))
    draft.addresses = ["1.0.0.1"]
    draft.probeMode = .custom
    draft.probes = ["https://example.org/first", "https://example.org/second"]
    var reopened = NetworkDraft(try draft.documents())
    #expect(reopened.probeMode == .custom)
    #expect(reopened.probes == draft.probes)
    reopened.probeMode = .disabled
    reopened = NetworkDraft(try reopened.documents())
    #expect(reopened.probeMode == .disabled)
    #expect(reopened.probes == draft.probes)
}

@Test func networkReopensAppliedWireGuardEdits() throws {
    var profile = try ConfigDocument(fixture)
    profile.set("Interface", "DNS", "1.1.1.1")
    var fields = ["Interface/MTU": "1700", "Interface/DNS": "8.8.8.8", "Interface/Address": "fd00::2/64"]
    var draft = NetworkDraft(profile, wireGuardFields: fields)
    draft.mtu = "9000"
    draft.addresses = ["9.9.9.9"]
    let output = try draft.documents()
    for edit in try draft.wireGuardEdits() {
        fields[edit.section + "/" + edit.key] = edit.value
    }

    var reopened = NetworkDraft(output, wireGuardFields: fields)
    #expect(reopened.mtu == "9000")
    #expect(reopened.addresses == ["9.9.9.9"])
    #expect(try reopened.wireGuardEdits().isEmpty)
    #expect(try reopened.documents().profile == profile)

    for mtu in ["1279", "9001"] {
        reopened.mtu = mtu
        #expect(reopened.error == .mtu)
    }
    reopened.mtu = "1280"
    #expect(reopened.error == nil)
    #expect(NetworkDraft(output.profile).mtu == "1420")
    #expect(NetworkDraft(output.profile).addresses == ["1.1.1.1"])
}

@Test func vpnTargetPreflightsEffectiveNetwork() throws {
    var profile = try ConfigDocument("""
        [Interface]
        DNS = 9.9.9.9
        MTU = 1420
        [AccessKey]
        Type = wireguard
        MTU = 9000
        Address = fd00::2/64
        AllowedIPs = 1.0.0.0/8, fd00::/8
        """)
    try VPNTarget.validateNetwork(profile)
    profile.set("AccessKey", "AllowedIPs", "9.9.9.8/31")
    #expect(throws: NetworkDraft.Blocker.outsideScope(.dns(0))) { try VPNTarget.validateNetwork(profile) }
    profile.set("AccessKey", "DNS", "9.9.9.7")
    #expect(throws: NetworkDraft.Blocker.outsideScope(.dns(0))) { try VPNTarget.validateNetwork(profile) }
    profile.set("AccessKey", "DNS", "9.9.9.9")
    profile.set("AccessKey", "AllowedIPs", "9.9.9.8/31, invalid")
    #expect(throws: NetworkDraft.Blocker.unknownScope) { try VPNTarget.validateNetwork(profile) }
    profile.set("AccessKey", "AllowedIPs", "9.9.9.8/31")
    try VPNTarget.validateNetwork(profile)
    profile.set("Interface", "DoH", "https://dns.example/query")
    profile.set("Interface", "DoHBootstrap", "bad")
    #expect(throws: NetworkDraft.Blocker.invalid(.bootstrap(0))) { try VPNTarget.validateNetwork(profile) }
    profile.set("Interface", "DoHBootstrap", "9.9.9.9")
    #expect(throws: NetworkDraft.Blocker.unsupportedDoH) { try VPNTarget.validateNetwork(profile) }
}
