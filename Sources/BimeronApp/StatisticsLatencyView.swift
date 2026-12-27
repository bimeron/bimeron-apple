import BimeronStatistics
import SwiftUI

struct StatisticsLatencyView: View {
    let state: EndpointLatency.State
    let locale: Locale
    let translate: (String) -> String
    var refresh: (() -> Void)?

    var body: some View {
        let value = StatisticsPresentation.latency(state, locale: locale)
            ?? translate(state == .pending ? "Measuring latency…" : "Unavailable")
        if let refresh {
            Button(action: refresh) {
                HStack(spacing: 6) {
                    Text(verbatim: value)
                    Image(systemName: "arrow.clockwise")
                }
            }
            .disabled(state == .pending)
            .accessibilityLabel(translate("ICMP"))
            .accessibilityValue(value)
        } else {
            LabeledContent(translate("ICMP"), value: value)
        }
    }
}

/// Only a provider that can probe this exact binding may supply this capability.
struct StatisticsLatencyCapability {
    let binding: EndpointLatency.Binding
    let probe: @MainActor (EndpointLatency.Request) async -> Duration?

    func matches(_ snapshot: ConnectionStatistics?) -> Bool {
        !binding.endpoint.isEmpty && snapshot?.status == .connected
            && snapshot?.token == binding.token && snapshot?.latest != nil && snapshot?.needsResync == false
    }

    @MainActor func measure(_ request: EndpointLatency.Request) async -> Duration? {
        guard request.binding == binding else { return nil }
        return await probe(request)
    }
}

struct BoundStatisticsLatencyView: View {
    let capability: StatisticsLatencyCapability
    let locale: Locale
    let translate: (String) -> String
    @State private var scheduler = EndpointLatency()
    @State private var probeTask: Task<Void, Never>?
    @State private var origin = ContinuousClock.now

    var body: some View {
        StatisticsLatencyView(state: scheduler.state, locale: locale, translate: translate) {
            tick(manual: true)
        }
        .task(id: capability.binding) {
            reset()
            while !Task.isCancelled {
                tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
        .onDisappear { reset() }
    }

    private func tick(manual: Bool = false) {
        let request = scheduler.poll(capability.binding, at: origin.duration(to: .now), manual: manual)
        guard let request else {
            if scheduler.state != .pending { probeTask?.cancel() }
            return
        }
        probeTask?.cancel()
        probeTask = Task {
            let latency = await capability.measure(request)
            guard !Task.isCancelled else { return }
            scheduler.complete(request, latency: latency, at: origin.duration(to: .now))
        }
    }

    private func reset() {
        probeTask?.cancel()
        probeTask = nil
        _ = scheduler.poll(nil, at: origin.duration(to: .now))
    }
}
