#if DEBUG
import BimeronSSHAuth
import Foundation
import Testing
@testable import BimeronApp

@MainActor
struct SSConfConsentFixtureTests {
    private let start = Date(timeIntervalSince1970: 1000)

    @Test func approvalDeliversExactHopOnce() throws {
        let flow = SSConfConsentFixtureFlow()
        var replies: [SSConfRedirect?] = []
        try flow.begin(now: start) { _, hop in replies.append(hop) }
        let item = try #require(flow.pending)
        #expect(replies.isEmpty)
        flow.finish(item.request, approve: true, now: start)
        flow.windowClosed(now: start)
        #expect(flow.pending == nil)
        #expect(replies == [item.request.redirect])
    }

    @Test func refusalAndExpiredApprovalNeverDeliverHop() throws {
        let flow = SSConfConsentFixtureFlow()
        var replies: [SSConfRedirect?] = []
        try flow.begin(now: start) { _, hop in replies.append(hop) }
        let first = try #require(flow.pending)
        flow.windowClosed(now: start)
        try flow.begin(now: start) { _, hop in replies.append(hop) }
        let second = try #require(flow.pending)
        flow.finish(first.request, approve: true, now: start)
        #expect(flow.pending?.id == second.id)
        flow.finish(second.request, approve: true, now: start.addingTimeInterval(15))
        #expect(flow.pending == nil)
        #expect(replies == [nil, nil])
    }
}
#endif
