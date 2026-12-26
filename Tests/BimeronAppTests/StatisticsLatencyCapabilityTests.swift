import BimeronStatistics
import Testing
@testable import BimeronApp

@Test @MainActor func latencyProbeRequiresAnExactConnectedBinding() async throws {
    var statistics = ConnectionStatistics(staleAfter: .seconds(10), historyLimit: 2, eventLimit: 0)
    let identity = ConnectionStatistics.Identity(instance: "fixture", session: "one")
    let original = statistics.confirm(identity)
    statistics.observe(token: original, sequence: 1, at: .zero, status: .connected, counters: nil)
    let binding = EndpointLatency.Binding(token: original, endpoint: "fixture")
    var received: [EndpointLatency.Request] = []
    let capability = StatisticsLatencyCapability(binding: binding, probe: { request in
        received.append(request)
        return .milliseconds(41)
    })

    #expect(capability.matches(statistics))
    #expect(!capability.matches(nil))
    var scheduler = EndpointLatency()
    let requested = scheduler.poll(binding, at: .zero)
    let request = try #require(requested)
    let value = await capability.measure(request)
    #expect(value == .milliseconds(41))

    let newToken = statistics.confirm(identity)
    statistics.observe(token: newToken, sequence: 2, at: .seconds(1), status: .connected, counters: nil)
    #expect(!capability.matches(statistics))
    let nextBinding = EndpointLatency.Binding(token: newToken, endpoint: "fixture")
    let requestedNext = scheduler.poll(nextBinding, at: .seconds(1))
    let next = try #require(requestedNext)
    let wrong = await capability.measure(next)
    #expect(wrong == nil)
    #expect(received == [request])
    scheduler.complete(request, latency: value, at: .seconds(2))
    #expect(scheduler.state == .pending)
    #expect(scheduler.poll(nextBinding, at: .seconds(2), manual: true) == nil)
    #expect(scheduler.poll(nextBinding, at: .seconds(6)) == nil)
    #expect(scheduler.state == .unavailable)
}

@Test @MainActor func profilesDiagnosticsPassesInjectedLatencyCapabilityOnly() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let ordinary = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {})
    #expect(ordinary.diagnostics().session == nil)
    #expect(ordinary.diagnostics().statistics.latencyCapability == nil)

    var statistics = ConnectionStatistics(staleAfter: .seconds(10), historyLimit: 2, eventLimit: 0)
    let token = statistics.confirm(.init(instance: "fixture", session: "one"))
    let binding = EndpointLatency.Binding(token: token, endpoint: "fixture")
    let capability = StatisticsLatencyCapability(binding: binding, probe: { _ in
        Issue.record("Fixture construction must not probe")
        return nil
    })
    let injected = ProfilesView(model: model, add: {}, edit: { _ in }, remove: {}, latencyCapability: capability)
    #expect(injected.diagnostics().statistics.latencyCapability?.binding == binding)
}
