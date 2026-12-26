import Foundation
import Testing
@testable import BimeronApp

@MainActor final class OfflineDiagnosticsPeer {
    var commands: [String] = []
    var phase: String?
    var jobID = "job_token"
    var session = "session"
    var rejectCancel = false
    var rejectResult = false
    var nextJobID: String?
    var snapshotShape: String?
    var innerAttempt = 1
    var innerSession: String?
    var active = true
    var mode = "vpn"
    var state = "connected"

    func makeSession() async throws -> VPNDiagnosticsSession {
        let session = try await VPNDiagnosticsOfflineWire.providerSession(enableOfflineFixtureJobs: true, exchange: exchange)
        return try #require(session)
    }

    func exchange(_ bytes: Data) throws -> Data? {
        let request = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let command = try #require(request["command"] as? String)
        #expect(request["version"] as? Int == 1)
        commands.append(command)
        if command == "snapshot" {
            let job = phase == nil ? "" : ",\"job_id\":\"\(jobID)\""
            let snapshot = snapshotShape ?? """
            {"status":{"State":"\(state)","Attempt":\(innerAttempt),
            "Session":{"id":"\(innerSession ?? session)","active":\(active),"mode":"\(mode)"}}}
            """
            return Data("""
            {"version":1,"result":{"instance":"instance","session":"\(session)","attempt":1\(job),
            "event_drops":0,"snapshot":\(snapshot)}}
            """.utf8)
        }
        #expect(request["instance"] as? String == "instance")
        #expect(request["session"] as? String == "session")
        #expect(request["attempt"] as? Int == 1)
        switch command {
        case "start":
            #expect(request["mode"] as? String == "offline")
            #expect(request["job_id"] == nil)
            if let nextJobID { jobID = nextJobID }
            phase = "running"
        case "cancel":
            #expect(request["job_id"] as? String == jobID)
            if rejectCancel { return Data(#"{"version":1,"error":"unknown_job"}"#.utf8) }
            phase = "cancelled"
        case "result":
            #expect(request["job_id"] as? String == jobID)
            if rejectResult { return Data(#"{"version":1,"error":"unknown_job"}"#.utf8) }
        default:
            Issue.record("Unexpected command: \(command)")
        }
        return Data("""
        {"version":1,"result":{"instance":"instance","session":"\(session)","attempt":1,
        "job_id":"\(jobID)","mode":"offline","phase":"\(phase ?? "running")",
        "completed":2,"dns":"nodata","icmp":"unavailable"}}
        """.utf8)
    }
}

@Test @MainActor func offlineWireJobsThroughProfilesDiagnostics() async throws {
    let peer = OfflineDiagnosticsPeer()
    let session = try await peer.makeSession()
    let settings = try IsolatedAppSettings()
    let app = try isolatedActionModel(settings: settings)
    let profiles = ProfilesView(model: app, add: {}, edit: { _ in }, remove: {}, diagnosticsSession: session)
    let screen = profiles.diagnostics(selectedTab: .details)
    let model = try #require(screen.session?.model)
    #expect(screen.session?.recovery == nil)
    #expect(profilesWithoutFixture(app).session == nil)

    await model.refresh()
    await model.start(.series)
    #expect(peer.commands == ["snapshot", "snapshot"])
    await model.start(.quick)
    #expect(model.canStop)
    #expect(model.text.contains("ICMP: unavailable"))
    #expect(!model.text.contains("IPv4"))

    peer.rejectCancel = true
    let partial = model.text
    await model.stop()
    #expect(model.problem != nil && model.text == partial)
    peer.rejectCancel = false
    await model.refresh()
    await model.stop()
    #expect(model.job?.phase == .stopped)
    #expect(model.text.contains("phase: cancelled"))
    #expect(model.text.contains("DNS: nodata"))
    #expect(model.job?.outcomes == [.noAddress])

    let export = VPNDiagnosticsExportState()
    let visibleReport = model.text
    var data = Data()
    export.save(visibleReport, chooseDestination: { nil }, write: { _, _ in
        Issue.record("Cancelled Save must not write")
    })
    export.save(visibleReport, chooseDestination: { URL(fileURLWithPath: "/fixture/report.txt") },
                write: { text, _ in data = Data(text.utf8) })
    #expect(data == Data(visibleReport.utf8))

    peer.phase = "running"
    await model.refresh()
    #expect(model.problem != nil && model.text == visibleReport)
    peer.session = "replacement"
    await model.refresh()
    #expect(!model.canStop && model.text == visibleReport)
    try saveA14HostedView(screen, screen: "215-offline-wire-partial")
}

@MainActor private func profilesWithoutFixture(_ model: AppModel) -> VPNDiagnosticsSnapshotView<StatisticsView> {
    ProfilesView(model: model, add: {}, edit: { _ in }, remove: {}).diagnostics()
}

@Test(arguments: ["attempt", "session", "inactive", "mode", "state", "null"])
@MainActor func offlineWireRejectsInvalidSnapshotBeforeJobCommands(mismatch: String) async {
    let peer = OfflineDiagnosticsPeer()
    peer.phase = "running"
    switch mismatch {
    case "attempt": peer.innerAttempt = 2
    case "session": peer.innerSession = "another-session"
    case "inactive": peer.active = false
    case "mode": peer.mode = "proxy"
    case "state": peer.state = "reconnecting"
    default: peer.snapshotShape = "null"
    }
    await #expect(throws: (any Error).self) {
        try await peer.makeSession()
    }
    #expect(peer.commands == ["snapshot"])
}

@Test @MainActor func offlineWireRevalidatesBeforeStartResultAndCancel() async throws {
    let peer = OfflineDiagnosticsPeer()
    let session = try await peer.makeSession()
    let model = session.model
    await model.refresh()
    peer.innerAttempt = 2
    await model.start(.quick)
    #expect(peer.commands.allSatisfy { $0 == "snapshot" })

    peer.innerAttempt = 1
    await model.refresh()
    await model.start(.quick)
    #expect(model.canStop)
    peer.commands.removeAll()
    peer.innerSession = "another-session"
    await model.stop()
    #expect(peer.commands == ["snapshot"])
    peer.commands.removeAll()
    await model.refresh()
    #expect(!peer.commands.isEmpty && peer.commands.allSatisfy { $0 == "snapshot" })
}

@Test(arguments: [false, true])
@MainActor func offlineWireRefreshesReplacementBeforeDispatchingStart(displayedTerminalJob: Bool) async throws {
    let peer = OfflineDiagnosticsPeer()
    if displayedTerminalJob { peer.phase = "cancelled" }
    let session = try await peer.makeSession()
    let model = session.model
    await model.refresh()
    #expect(model.canStart)
    #expect(model.job?.stamp.id == (displayedTerminalJob ? "job_token" : nil))

    peer.commands.removeAll()
    peer.jobID = "replacement_job"
    peer.phase = "running"
    await model.start(.quick)
    #expect(peer.commands == ["snapshot", "snapshot", "result"])
    #expect(model.job?.stamp.id == "replacement_job")
    #expect(model.job?.phase == .running)
    #expect(model.canStop && !model.canStart)
    #expect(model.text.contains("job_id: replacement_job"))
}

@Test @MainActor func offlineWireClearsTerminalTargetWhenSnapshotBecomesIdle() async throws {
    let peer = OfflineDiagnosticsPeer()
    peer.phase = "cancelled"
    let session = try await peer.makeSession()
    let model = session.model
    await model.refresh()
    #expect(model.job?.stamp.id == "job_token")
    #expect(model.job?.phase == .stopped)
    let oldReport = model.text
    #expect(!oldReport.isEmpty)

    peer.phase = nil
    peer.commands.removeAll()
    await model.start(.quick)
    #expect(peer.commands == ["snapshot", "snapshot"])
    #expect(model.job == nil && model.canStart)
    #expect(model.text == oldReport)

    peer.jobID = "next_job"
    peer.commands.removeAll()
    await model.start(.quick)
    #expect(peer.commands == ["snapshot", "start", "snapshot", "result"])
    #expect(model.job?.stamp.id == "next_job")
    #expect(model.text.contains("job_id: next_job"))
}

@Test @MainActor func offlineWireIgnoresRetiredJobAfterVerifiedIdle() async throws {
    let peer = OfflineDiagnosticsPeer()
    peer.phase = "cancelled"
    let session = try await peer.makeSession()
    let model = session.model
    await model.refresh()
    let lastReport = model.text
    #expect(model.job?.phase == .stopped)

    peer.phase = nil
    await model.refresh()
    #expect(model.job == nil && model.canStart)

    peer.phase = "cancelled"
    await model.refresh()
    #expect(model.job == nil && !model.canStop)
    #expect(model.text == lastReport)

    peer.jobID = "fresh_job"
    peer.phase = "running"
    await model.refresh()
    #expect(model.job?.stamp.id == "fresh_job" && model.canStop)
    #expect(model.text.contains("job_id: fresh_job"))
}

@Test @MainActor func providerJobsAreDisabledWithoutFixtureOptIn() async throws {
    let peer = OfflineDiagnosticsPeer()
    let session = try await VPNDiagnosticsOfflineWire.providerSession(exchange: peer.exchange)
    #expect(session == nil)
    #expect(peer.commands.isEmpty)
}

@Test @MainActor func offlineWireKeepsPreviousReportUntilNewResultIsVerified() async throws {
    let peer = OfflineDiagnosticsPeer()
    peer.phase = "cancelled"
    let model = try await peer.makeSession().model
    await model.refresh()
    let verified = model.text
    #expect(verified.contains("job_id: job_token"))

    peer.nextJobID = "next_job"
    peer.rejectResult = true
    peer.commands.removeAll()
    await model.start(.quick)
    #expect(peer.commands == ["snapshot", "start", "snapshot", "result", "snapshot", "result"])
    #expect(model.problem != nil && model.text == verified)
    #expect(model.job == nil && !model.canStop && !model.canStart)

    peer.rejectResult = false
    await model.refresh()
    #expect(model.problem == nil && model.job?.stamp.id == "next_job" && model.canStop)
    #expect(model.text.contains("job_id: next_job"))
}
