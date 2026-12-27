import BimeronModel
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@Test @MainActor func dnsSheetAcceptsEditsAndReopensWithoutCanceledChanges() throws {
    var saved = NetworkDraft(try ConfigDocument("[Interface]\nDNS = 999\n"))
    var editing: NetworkDraft?
    let destination = Binding(get: { saved }, set: { saved = $0 })
    let sheet = Binding(get: { editing }, set: { editing = $0 })

    NetworkSettingsForm.openDNS(from: saved, into: sheet)
    let draft = Binding(get: { editing ?? saved }, set: { editing = $0 })
    try #require(editing != nil)
    #expect(NetworkDNSForm.initialFocus(for: draft.wrappedValue) == .dns(0))
    draft.addresses.wrappedValue = ["1.1.1.1"]
    draft.encrypted.wrappedValue = true
    #expect(NetworkDNSForm.initialFocus(for: draft.wrappedValue) == nil)

    let cloudflare = NetworkDraft.Server.presets[0].1
    #expect(NetworkDNSForm.appendRow(cloudflare, to: draft.servers) == 0)
    let custom = try #require(NetworkDNSForm.appendRow(.init(), to: draft.servers))
    #expect(NetworkDNSForm.initialFocus(for: draft.wrappedValue) == .url(custom))
    var servers = draft.servers.wrappedValue
    try #require(servers.indices.contains(custom))
    servers[custom].url = "https://dns.example/query"
    draft.servers.wrappedValue = servers
    #expect(NetworkDNSForm.initialFocus(for: draft.wrappedValue) == .bootstrap(custom))
    servers[custom].bootstrap = "9.9.9.9"
    draft.servers.wrappedValue = servers
    NetworkDNSForm.moveRow(in: draft.servers, from: custom, to: 0)

    NetworkSettingsForm.closeDNS(accept: true, editing: sheet, into: destination)
    #expect(editing == nil)
    #expect(try saved.documents().profile.value("Interface", "DoH") == "https://dns.example/query,\(cloudflare.url)")
    #expect(try saved.documents().profile.value("Interface", "DNS") == "1.1.1.1")

    NetworkSettingsForm.openDNS(from: saved, into: sheet)
    try #require(editing != nil)
    #expect(draft.encrypted.wrappedValue)
    #expect(draft.servers.wrappedValue.last == cloudflare)
    draft.encrypted.wrappedValue = false
    draft.addresses.wrappedValue = ["8.8.8.8"]
    NetworkSettingsForm.closeDNS(accept: false, editing: sheet, into: destination)

    NetworkSettingsForm.openDNS(from: saved, into: sheet)
    let reopened = try #require(editing)
    #expect(reopened.encrypted)
    #expect(reopened.addresses == ["1.1.1.1"])
    #expect(reopened.servers.first?.url == "https://dns.example/query")
    #expect(NetworkDNSForm.initialFocus(for: reopened) == nil)
}

@Test @MainActor func dnsPresetIsRecognizedOnlyForMatchingURLAndBootstrap() {
    var preset = NetworkDraft.Server.presets[0].1
    #expect(NetworkDNSForm.presetName(for: preset) == "Cloudflare")
    preset.bootstrap = "9.9.9.9"
    #expect(NetworkDNSForm.presetName(for: preset) == nil)
}

@Test @MainActor func networkFormShowsAutomaticAssignmentWithoutConfirmedInterface() {
    let english: (String) -> String = { Localization.text($0, language: "en") }
    let russian: (String) -> String = { Localization.text($0, language: "ru") }
    #expect(NetworkSettingsForm.systemInterfaceValue(nil, translate: english) == "Assigned automatically by macOS")
    #expect(NetworkSettingsForm.systemInterfaceValue("  ", translate: russian) == "Назначается macOS автоматически")
    #expect(NetworkSettingsForm.systemInterfaceValue("utun7", translate: russian) == "utun7")
}

@Test @MainActor func dnsPresetEditsPersistAcrossSheetAndDocumentReopening() throws {
    var saved = NetworkDraft(try ConfigDocument("[Interface]\n"))
    var editing: NetworkDraft?
    let destination = Binding(get: { saved }, set: { saved = $0 })
    let sheet = Binding(get: { editing }, set: { editing = $0 })
    NetworkSettingsForm.openDNS(from: saved, into: sheet)
    let draft = Binding(get: { editing ?? saved }, set: { editing = $0 })
    draft.encrypted.wrappedValue = true
    let index = try #require(NetworkDNSForm.appendRow(NetworkDraft.Server.presets[0].1, to: draft.servers))
    let server = draft.servers[index]
    #expect(NetworkDNSForm.presetName(for: server.wrappedValue) == "Cloudflare")
    server.url.wrappedValue = "https://dns.example/custom"
    server.bootstrap.wrappedValue = "9.9.9.9, 149.112.112.112"
    #expect(NetworkDNSForm.presetName(for: server.wrappedValue) == nil)

    NetworkSettingsForm.closeDNS(accept: true, editing: sheet, into: destination)
    saved = NetworkDraft(try saved.documents().profile)
    NetworkSettingsForm.openDNS(from: saved, into: sheet)
    let reopened = try #require(editing?.servers.first)
    #expect(reopened.url == "https://dns.example/custom")
    #expect(reopened.bootstrap == "9.9.9.9,149.112.112.112")
}

@Test @MainActor func editorRejectsUnboundNetworkInterfaceSnapshots() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let document = try ConfigDocument.new(name: "Fixture", key: "ss://aes-256-gcm:fixture@example.invalid:8388")
    let profile = StoredProfile(document: document)
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let snapshot = NetworkInterfaceSnapshot(owner: owner, name: "utun7")
    let otherAttempt = TunnelIdentity(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID)
    let otherInstance = TunnelIdentity(profileID: owner.profileID, attemptID: owner.attemptID, instanceID: UUID())

    for current in [nil, otherAttempt, otherInstance] as [TunnelIdentity?] {
        let editor = EditorView(model: model, profile: profile, interfaceObservation: {
            current.map { (snapshot, .init(libraryID: profile.id, identity: $0)) }
        })
        #expect(editor.actualNetworkInterface == nil)
    }

    let otherProfile = StoredProfile(document: document)
    let wrongProfile = EditorView(model: model, profile: otherProfile, interfaceObservation: { (snapshot, .init(libraryID: profile.id, identity: owner)) })
    #expect(wrongProfile.actualNetworkInterface == nil)
    let creation = EditorView(model: model, profile: profile, creating: true, interfaceObservation: { (snapshot, .init(libraryID: profile.id, identity: owner)) })
    #expect(creation.actualNetworkInterface == nil)
    let invalidName = NetworkInterfaceSnapshot(owner: owner, name: "utun")
    let invalid = EditorView(model: model, profile: profile, interfaceObservation: { (invalidName, .init(libraryID: profile.id, identity: owner)) })
    #expect(invalid.actualNetworkInterface == nil)
    #expect(EditorView(model: model, profile: profile).actualNetworkInterface == nil)
}

@Test @MainActor func editorProjectsInterfaceOnlyFromAcceptedProviderReplyAndCurrentOwner() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let document = try ConfigDocument.new(name: "Fixture", key: "ss://aes-256-gcm:fixture@example.invalid:8388")
    let profile = StoredProfile(document: document)
    let owner = TunnelIdentity(profileID: UUID(), attemptID: UUID(), instanceID: UUID())
    let replacement = TunnelIdentity(profileID: owner.profileID, attemptID: UUID(), instanceID: owner.instanceID)
    let payload = """
        {"version":1,"result":{"instance":"fixture-core","session":"fixture-session","attempt":1,"event_drops":0,"local_diagnostics":true,
        "provider_network_evidence":{"interface_name":"utun7","dns_servers":["198.18.0.2"],"dns_match_domains":[""],
        "dns_protection":"unknown","traffic_protection":"unknown"},
        "snapshot":{"status":{"State":"connected","Attempt":1,
        "Session":{"id":"fixture-session","active":true,"mode":"vpn"}}}}}
        """

    func projectedName(_ payload: String, currentOwner: TunnelIdentity?) throws -> String? {
        let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(payload.utf8))
        let editor = EditorView(model: model, profile: profile, initialTab: .network, interfaceObservation: {
            guard let currentOwner,
                  let observation = reply.confirmedNetworkInterface(observedOwner: owner, connectedOwner: currentOwner)
            else { return nil }
            return (observation, .init(libraryID: profile.id, identity: currentOwner))
        })
        return editor.actualNetworkInterface
    }

    var configured = document
    configured.set("Interface", "DNS", "9.9.9.9")
    let reply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(payload.utf8))
    let evidence = try #require(reply.confirmedNetworkEvidence(observedOwner: owner, connectedOwner: owner))
    #expect(NetworkDraft(configured).addresses == ["9.9.9.9"])
    #expect(evidence.appliedDNSServers == ["198.18.0.2"])
    #expect(evidence.appliedDNSMatchDomains == [""])
    #expect(reply.confirmedNetworkEvidence(observedOwner: owner, connectedOwner: replacement) == nil)
    let appliedOnly = payload.replacingOccurrences(of: #""interface_name":"utun7","#, with: "")
    let appliedReply = try JSONDecoder().decode(ProviderStatisticsSnapshot.self, from: Data(appliedOnly.utf8))
    #expect(appliedReply.confirmedNetworkEvidence(observedOwner: owner, connectedOwner: owner)?.appliedDNSServers == ["198.18.0.2"])
    #expect(appliedReply.confirmedNetworkInterface(observedOwner: owner, connectedOwner: owner) == nil)

    #expect(profile.id != owner.profileID)
    #expect(try projectedName(payload, currentOwner: owner) == "utun7")
    #expect(try projectedName(payload, currentOwner: replacement) == nil)
    #expect(try projectedName(payload, currentOwner: nil) == nil)
    for (from, to) in [
        (#""version":1"#, #""version":2"#),
        (#""local_diagnostics":true"#, #""local_diagnostics":false"#),
        (#""provider_network_evidence":{"interface_name":"utun7","#,
         #""interface_name":"utun7","provider_network_evidence":{"dns_unused":null,"#),
        (#""interface_name":"utun7","#, ""),
        (#""interface_name":"utun7""#, #""interface_name":null"#),
        (#""interface_name":"utun7""#, #""interface_name":"Bimeron""#),
        (#""Attempt":1"#, #""Attempt":2"#),
        (#""id":"fixture-session""#, #""id":"another-session""#),
        (#""State":"connected""#, #""State":"connecting""#),
        (#""active":true"#, #""active":false"#)
    ] {
        #expect(try projectedName(payload.replacingOccurrences(of: from, with: to),
                                  currentOwner: owner) == nil)
    }
}

@Test @MainActor func dnsBindingStaysReadableDuringSheetDismissal() throws {
    let source = NetworkDraft(try ConfigDocument("[Interface]\nDNS = 1.1.1.1\n"))
    var editing: NetworkDraft? = source
    let sheet = Binding(get: { editing }, set: { editing = $0 })
    var presentation = UUID()
    let openingPresentation = presentation
    let isCurrent = { presentation == openingPresentation }
    let draft = NetworkSettingsForm.dnsEditingBinding(sheet, fallback: source, isCurrent: isCurrent)
    let presented = NetworkSettingsForm.dnsPresentationBinding(sheet, isCurrent: isCurrent)
    draft.addresses.wrappedValue = ["8.8.8.8"]
    #expect(editing?.addresses == ["8.8.8.8"])
    editing = nil
    #expect(draft.wrappedValue.addresses == ["1.1.1.1"])
    draft.addresses.wrappedValue = ["9.9.9.9"]
    #expect(editing == nil)

    presentation = UUID()
    var next = source
    next.addresses = ["8.8.4.4"]
    editing = next
    #expect(draft.wrappedValue.addresses == ["1.1.1.1"])
    #expect(!presented.wrappedValue)
    draft.addresses.wrappedValue = ["9.9.9.9"]
    presented.wrappedValue = false
    #expect(editing?.addresses == ["8.8.4.4"])
}
