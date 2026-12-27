import BimeronStatistics
import Foundation
import SwiftUI
import Testing
@testable import BimeronApp

@MainActor private func latencyStatistics() -> ConnectionStatistics {
    var statistics = ConnectionStatistics(staleAfter: .seconds(10), historyLimit: 2, eventLimit: 0)
    let token = statistics.confirm(.init(instance: "fixture", session: "2:session"))
    statistics.observe(token: token, sequence: 1, at: .zero, status: .connected, counters: nil)
    return statistics
}

@MainActor private func verifiedFixture(ownerByte: UInt8 = 0x7f,
                                        exclusive: Bool = true) async throws -> ProviderLatencyWire.VerifiedEndpoint {
    let owner = Data(repeating: ownerByte, count: 32)
    let discovered = try await VPNDiagnosticsProviderTransport.discover(
        enableProviderJobs: true, startupOwner: owner, ownsConnection: { true },
        sendProviderMessage: { data in
            let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(request["diagnostics_owner"] as? String == owner.base64EncodedString())
            return Data(snapshotFixture.replacingOccurrences(of: #""event_drops":0"#,
                with: #""event_drops":0,"local_diagnostics":true"#).utf8)
        })
    let capability = try #require(discovered)
    return .init(session: capability.binding, endpoint: "fixture-endpoint",
                 exclusiveJobWriter: exclusive, owner: capability, icmpSupported: true)
}

private let snapshotFixture = #"{"version":1,"result":{"instance":"fixture","session":"session","attempt":2,"event_drops":0,"snapshot":{"status":{"State":"connected","Attempt":2,"Session":{"id":"session","active":true,"mode":"vpn"}}}}}"#
private let completedFixture = #"{"version":1,"result":{"instance":"fixture","session":"session","attempt":2,"mode":"icmp","job_id":"job","phase":"complete","completed":1,"icmp":"measured","icmp_ms":41}}"#

@Test @MainActor func providerLatencyUsesBoundDiagnosticsJobOnlyWithEvidence() async throws {
    var verified: ProviderLatencyWire.VerifiedEndpoint?
    var commands: [String] = []
    let wire = ProviderLatencyWire(verifiedEndpoint: { verified }, exchange: { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(request["command"] as? String)
        commands.append(command)
        #expect(request["diagnostics_owner"] as? String == Data(repeating: 0x7f, count: 32).base64EncodedString())
        switch command {
        case "snapshot":
            let body = commands.count == 1 ? snapshotFixture
                : snapshotFixture.replacingOccurrences(of: #""event_drops":0"#, with: #""event_drops":0,"job_id":"job""#)
            return Data(body.utf8)
        case "start", "result":
            #expect(request["instance"] as? String == "fixture")
            #expect(request["session"] as? String == "session")
            #expect(request["attempt"] as? Int == 2)
            #expect(request["endpoint"] == nil)
            if command == "start" {
                #expect(request["mode"] as? String == "icmp")
                return Data(#"{"version":1,"result":{"instance":"fixture","session":"session","attempt":2,"mode":"icmp","job_id":"job","phase":"running","completed":0}}"#.utf8)
            }
            #expect(request["job_id"] as? String == "job")
            return Data(completedFixture.utf8)
        default:
            Issue.record("Unexpected diagnostics command")
            return nil
        }
    })
    let statistics = latencyStatistics()
    #expect(wire.capability(for: statistics) == nil)
    #expect(commands.isEmpty)
    verified = try await verifiedFixture()
    let capability = try #require(wire.capability(for: statistics))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let value = await capability.measure(request)
    #expect(value == .milliseconds(41))
    #expect(commands == ["snapshot", "start", "result", "snapshot"])
}

@Test(arguments: [
    completedFixture.replacingOccurrences(of: #""icmp_ms":41"#, with: #""icmp_ms":41,"http_status":404"#),
    completedFixture.replacingOccurrences(of: #""icmp_ms":41"#, with: #""https":"404""#),
    completedFixture.replacingOccurrences(of: #""attempt":2"#, with: #""attempt":3"#),
    #"{"version":1,"error":"unsupported"}"#
])
@MainActor func providerLatencyRejectsUnboundOrNonICMPReplies(reply: String) async throws {
    var exchanges = 0
    let endpoint = try await verifiedFixture()
    let wire = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { _ in
        exchanges += 1
        return Data((exchanges == 1 ? snapshotFixture : reply).utf8)
    })
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let value = await capability.measure(request)
    #expect(value == nil)
    #expect(exchanges == 2)
}

@Test @MainActor func providerLatencyStopsWhenEvidenceDisappearsDuringReply() async throws {
    var verified: ProviderLatencyWire.VerifiedEndpoint? = try await verifiedFixture()
    var exchanges = 0
    let wire = ProviderLatencyWire(verifiedEndpoint: { verified }, exchange: { _ in
        exchanges += 1
        verified = nil
        return Data(snapshotFixture.utf8)
    })
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let value = await capability.measure(request)
    #expect(value == nil)
    #expect(exchanges == 1)
    #expect(wire.capability(for: latencyStatistics()) == nil)
}

@Test @MainActor func profilesPassesOnlyExplicitlyInjectedLatencyWire() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let wire = ProviderLatencyWire(verifiedEndpoint: { nil }, exchange: { _ in
        Issue.record("Opening Diagnostics must not send a Ping")
        return nil
    })
    let normal = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {})
    #expect(normal.diagnostics(selectedTab: .details).statistics.providerLatency == nil)
    let injected = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {}, providerLatency: wire)
    #expect(injected.diagnostics(selectedTab: .details).statistics.providerLatency === wire)
}
@Test(arguments: [true, false])
@MainActor func providerLatencyCancelsOwnedJobOnTaskCancellationOrTimeout(cancelTask: Bool) async throws {
    let owned = try await verifiedFixture()
    var instant = ContinuousClock.now
    var commands: [String] = []
    let wire = ProviderLatencyWire(verifiedEndpoint: { owned }, now: { instant }, exchange: { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(request["command"] as? String)
        commands.append(command)
        #expect(request["diagnostics_owner"] as? String == Data(repeating: 0x7f, count: 32).base64EncodedString())
        switch command {
        case "snapshot":
            return Data(snapshotFixture.utf8)
        case "start":
            if cancelTask {
                withUnsafeCurrentTask { $0?.cancel() }
            } else {
                instant += .seconds(5)
            }
            return Data(runningLatencyFixture.utf8)
        case "cancel":
            #expect(!Task.isCancelled)
            #expect(request["job_id"] as? String == "job")
            #expect(request["instance"] as? String == "fixture")
            #expect(request["session"] as? String == "session")
            #expect(request["attempt"] as? Int == 2)
            return Data(runningLatencyFixture.replacingOccurrences(of: "running", with: "cancelled").utf8)
        default:
            Issue.record("Polling continued after cancellation or timeout")
            return nil
        }
    })
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let task = Task { await capability.measure(request) }
    let value = await task.value
    #expect(value == nil)
    #expect(commands == ["snapshot", "start", "cancel"])
}

@Test(arguments: [true, false])
@MainActor func providerLatencyDoesNotCancelExistingOrUnclaimedJob(exclusiveWriter: Bool) async throws {
    let endpoint = try await verifiedFixture(exclusive: exclusiveWriter)
    var commands: [String] = []
    let wire = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(request["command"] as? String)
        commands.append(command)
        #expect(request["diagnostics_owner"] as? String == Data(repeating: 0x7f, count: 32).base64EncodedString())
        if command == "snapshot" {
            let response = exclusiveWriter
                ? snapshotFixture.replacingOccurrences(of: #""event_drops":0"#, with: #""event_drops":0,"job_id":"job""#)
                : snapshotFixture
            return Data(response.utf8)
        }
        withUnsafeCurrentTask { $0?.cancel() }
        return Data(runningLatencyFixture.utf8)
    })
    guard exclusiveWriter else {
        #expect(wire.capability(for: latencyStatistics()) == nil)
        #expect(commands.isEmpty)
        return
    }
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let task = Task { await capability.measure(request) }
    let value = await task.value
    #expect(value == nil)
    #expect(commands == ["snapshot", "start"])
}

private let runningLatencyFixture = #"{"version":1,"result":{"instance":"fixture","session":"session","attempt":2,"mode":"icmp","job_id":"job","phase":"running","completed":0}}"#

@Test @MainActor func providerLatencyRejectsReplyAfterOwnerRotation() async throws {
    let initial = try await verifiedFixture()
    let replacement = try await verifiedFixture(ownerByte: 0x42)
    var current = initial
    var commands: [String] = []
    let wire = ProviderLatencyWire(verifiedEndpoint: { current }, exchange: { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(request["command"] as? String)
        commands.append(command)
        #expect(request["diagnostics_owner"] as? String == Data(repeating: 0x7f, count: 32).base64EncodedString())
        if command == "snapshot" { return Data(snapshotFixture.utf8) }
        current = replacement
        return Data(runningLatencyFixture.utf8)
    })
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let value = await capability.measure(request)
    #expect(value == nil)
    #expect(commands == ["snapshot", "start"])
}

@Test @MainActor func providerLatencyDoesNotSendWhenOnlyLocalDiagnosticsIsAvailable() async throws {
    var endpoint = try await verifiedFixture()
    endpoint.icmpSupported = false
    let wire = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { _ in
        Issue.record("Local diagnostics capability must not send a Ping request")
        return nil
    })
    #expect(wire.capability(for: latencyStatistics()) == nil)
}

@Test(arguments: ["owned", "existing", "replaced"])
@MainActor func providerLatencyCleansCancelledStartThroughControllerSender(scenario: String) async throws {
    let owner = try await verifiedFixture()
    let originalSession = NSObject()
    var activeSession = originalSession
    var commands: [String] = []
    let send = PacketTunnelController.ownedDiagnosticsSender(preserveCancelledPingStartReceipt: true,
        ownsConnection: { activeSession === originalSession }, send: { bytes in
            let request = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let command = try #require(request["command"] as? String)
            commands.append(command)
            #expect(request["diagnostics_owner"] as? String == Data(repeating: 0x7f, count: 32).base64EncodedString())
            switch command {
            case "snapshot":
                let snapshot = scenario == "existing"
                    ? snapshotFixture.replacingOccurrences(of: #""event_drops":0"#, with: #""event_drops":0,"job_id":"job""#)
                    : snapshotFixture
                return Data(snapshot.utf8)
            case "start":
                withUnsafeCurrentTask { $0?.cancel() }
                if scenario == "replaced" { activeSession = NSObject() }
                return Data(runningLatencyFixture.utf8)
            case "cancel":
                #expect(!Task.isCancelled)
                #expect(activeSession === originalSession)
                #expect(request["job_id"] as? String == "job")
                return Data(runningLatencyFixture.replacingOccurrences(of: "running", with: "cancelled").utf8)
            default:
                Issue.record("Cancelled Ping must not poll")
                return nil
            }
        })
    let wire = ProviderLatencyWire(verifiedEndpoint: { owner }, exchange: send)
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let started = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(started)
    let task = Task { await capability.measure(request) }
    #expect(await task.value == nil)
    #expect(commands == (scenario == "owned" ? ["snapshot", "start", "cancel"] : ["snapshot", "start"]))
}

@Test @MainActor func providerLatencyDoesNotPublishReusedCompletedJob() async throws {
    let endpoint = try await verifiedFixture()
    let previous = snapshotFixture.replacingOccurrences(of: #""event_drops":0"#, with: #""event_drops":0,"job_id":"job""#)
    var commands: [String] = []
    let wire = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(request["command"] as? String)
        commands.append(command)
        return Data((command == "snapshot" ? previous : completedFixture).utf8)
    })
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let pending = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(pending)
    let value = await capability.measure(request)
    #expect(value == nil)
    #expect(commands == ["snapshot", "start"])
}

@Test(arguments: ["en", "ru"])
@MainActor func renderA14OfflineQuickCheckAndMeasuredPing(language: String) async throws {
    let endpoint = try await verifiedFixture()
    var pingCommands: [String] = []
    let ping = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { data in
        let packet = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(packet["command"] as? String)
        pingCommands.append(command)
        if command == "snapshot" {
            return Data((pingCommands.count == 1 ? snapshotFixture : snapshotFixture.replacingOccurrences(
                of: #""event_drops":0"#, with: #""event_drops":0,"job_id":"job""#)).utf8)
        }
        #expect(command == "start" && packet["mode"] as? String == "icmp")
        return Data(completedFixture.utf8)
    })
    let peer = OfflineDiagnosticsPeer()
    let session = try await peer.makeSession()
    let settings = try IsolatedAppSettings()
    let app = try isolatedActionModel(settings: settings)
    app.language = language
    let profiles = ProfilesView(model: app, add: {}, edit: { _ in }, remove: {},
                                diagnosticsSession: session, providerLatency: ping)
    let screen = profiles.diagnostics(selectedTab: .details)
    let model = try #require(screen.session?.model)
    await model.refresh()
    await model.start(.quick)
    await model.stop()
    #expect(model.job?.phase == .stopped && model.job?.outcomes == [.noAddress])
    let partial = model.text
    peer.session = "replacement"
    await model.refresh()
    #expect(model.problem != nil && model.text == partial)
    #expect(pingCommands.isEmpty)

    let quickCommands = peer.commands
    let statsTab = profiles.diagnostics(selectedTab: .statistics)
    let stats = StatisticsView(snapshot: latencyStatistics(), translate: statsTab.statistics.translate,
                               locale: statsTab.statistics.locale, providerLatency: statsTab.statistics.providerLatency)
    let statisticsScreen = VPNDiagnosticsSnapshotView(snapshot: statsTab.snapshot, statistics: stats,
                                                      translate: statsTab.translate, session: statsTab.session,
                                                      selectedTab: .statistics)
    let capability = try #require(statisticsScreen.statistics.activeLatencyCapability)
    var scheduler = EndpointLatency()
    let pending = scheduler.poll(capability.binding, at: .zero)
    let request = try #require(pending)
    let latency = await capability.measure(request)
    scheduler.complete(request, latency: latency, at: .milliseconds(41))
    #expect(scheduler.state == .measured(.milliseconds(41)))
    let locale = Locale(identifier: language)
    #expect(StatisticsPresentation.latency(scheduler.state, locale: locale) == (language == "ru" ? "41 мс" : "41 ms"))
    #expect(pingCommands == ["snapshot", "start", "snapshot"])
    #expect(peer.commands == quickCommands && model.text == partial)

    try saveA14HostedView(statisticsScreen, screen: "213-seven39-statistics-\(language)")
    try saveA14HostedView(screen, screen: "215-seven39-quick-partial-\(language)")
    try saveA14HostedView(StatisticsLatencyView(state: scheduler.state, locale: locale, translate: app.t),
                          screen: "213-seven39-icmp-\(language)")
}

@Test @MainActor func statisticsDropsPingCapabilityWhenLatestSampleExpires() async throws {
    let endpoint = try await verifiedFixture()
    let wire = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { _ in
        Issue.record("Expired statistics must not send a Ping")
        return nil
    })
    var statistics = latencyStatistics()
    let capability = try #require(wire.capability(for: statistics))
    #expect(capability.matches(statistics))
    statistics.advance(to: .seconds(10))
    #expect(statistics.latest == nil && statistics.status == .connected)
    #expect(wire.capability(for: statistics) == nil)
    #expect(!capability.matches(statistics))
    let screen = StatisticsView(snapshot: statistics, translate: { $0 },
                                locale: Locale(identifier: "en"), providerLatency: wire)
    #expect(screen.activeLatencyCapability == nil)
}

@Test @MainActor func providerLatencyManualRetryUsesFreshJobAfterRefusal() async throws {
    let endpoint = try await verifiedFixture()
    let runningSnapshot = snapshotFixture.replacingOccurrences(of: #""event_drops":0"#,
                                                               with: #""event_drops":0,"job_id":"job""#)
    var commands: [String] = []
    var refused = true
    var accepted = false
    let wire = ProviderLatencyWire(verifiedEndpoint: { endpoint }, exchange: { data in
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let command = try #require(request["command"] as? String)
        commands.append(command)
        if command == "snapshot" { return Data((accepted ? runningSnapshot : snapshotFixture).utf8) }
        #expect(command == "start" && request["mode"] as? String == "icmp")
        if refused { return Data(#"{"version":1,"error":"busy"}"#.utf8) }
        accepted = true
        return Data(completedFixture.utf8)
    })
    let capability = try #require(wire.capability(for: latencyStatistics()))
    var scheduler = EndpointLatency()
    let firstRequest = scheduler.poll(capability.binding, at: .zero)
    let first = try #require(firstRequest)
    let unavailable = await capability.measure(first)
    scheduler.complete(first, latency: unavailable, at: .milliseconds(50))
    #expect(scheduler.state == .unavailable)
    #expect(commands == ["snapshot", "start"])

    refused = false
    let retryRequest = scheduler.refresh(at: .seconds(1))
    let retry = try #require(retryRequest)
    let measured = await capability.measure(retry)
    scheduler.complete(retry, latency: measured, at: .seconds(2))
    #expect(scheduler.state == .measured(.milliseconds(41)))
    #expect(commands == ["snapshot", "start", "snapshot", "start", "snapshot"])
}
