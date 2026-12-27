import BimeronStatistics
import SwiftUI

struct StatisticsView: View {
    let snapshot: ConnectionStatistics?
    let translate: (String) -> String
    let locale: Locale

    var details: SessionObservations.Details?
    var latencyCapability: StatisticsLatencyCapability?
    var providerLatency: ProviderLatencyWire?

    var activeLatencyCapability: StatisticsLatencyCapability? {
        let capability = providerLatency == nil ? latencyCapability : providerLatency?.capability(for: snapshot)
        guard let capability, capability.matches(snapshot) else { return nil }
        return capability
    }

    var body: some View {
        let presentation = StatisticsPresentation(snapshot: snapshot)
        ScrollView {
            content(presentation)
            if let capability = activeLatencyCapability {
                BoundStatisticsLatencyView(capability: capability, locale: locale, translate: translate)
            }
        }
    }

    private func content(_ presentation: StatisticsPresentation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(translate("Connection statistics"))
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            metric("Download total", value: presentation.totals.map { StatisticsPresentation.bytes($0.bytesDown, locale: locale) })
            metric("Upload total", value: presentation.totals.map { StatisticsPresentation.bytes($0.bytesUp, locale: locale) })
            metric("Download rate", value: rate(presentation.rate?.bytesDownPerSecond))
            metric("Upload rate", value: rate(presentation.rate?.bytesUpPerSecond))
            if let details {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        Text("")
                        Text(translate("Active now"))
                        Text(translate("Total"))
                        Text(translate("Errors"))
                    }
                    .font(.caption.bold())
                    GridRow {
                        Text("TCP")
                        Text(count(details.tcpActive))
                        Text(count(details.tcp))
                        Text(count(details.tcpFailed))
                    }
                    GridRow {
                        Text("UDP")
                        Text(count(details.udpActive))
                        Text(count(details.udp))
                        Text(count(details.udpFailed))
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                metric("DNS queries", value: count(details.dns))
                metric("DNS errors", value: count(details.dnsFailed))
                metric("Route total", value: count(details.routes))
                metric("Routes via proxy", value: count(details.routedProxy))
                metric("Direct routes", value: count(details.routedDirect))
                metric("Blocked routes", value: count(details.routedBlock))
            }
            DisclosureGroup(translate("Retained observations")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(translate("Bounded history; gaps are unavailable observations."))
                        .foregroundStyle(.secondary)
                    if presentation.history.isEmpty {
                        Text(translate("No retained observations"))
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(presentation.history, id: \.elapsed) { sample in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(translate("Monotonic elapsed") + ": " + StatisticsPresentation.elapsed(sample.elapsed, locale: locale) + " " + translate("s"))
                                        metric("Download total", value: sample.counters.map { StatisticsPresentation.bytes($0.bytesDown, locale: locale) })
                                        metric("Upload total", value: sample.counters.map { StatisticsPresentation.bytes($0.bytesUp, locale: locale) })
                                        metric("Download rate", value: rate(sample.rate?.bytesDownPerSecond))
                                        metric("Upload rate", value: rate(sample.rate?.bytesUpPerSecond))
                                    }
                                }
                            }
                        }
                        .frame(height: 140)
                    }
                }
            }
            .font(.caption)
        }
        .monospacedDigit()
        .frame(maxWidth: 360, alignment: .leading)
    }

    private func count(_ value: Int64?) -> String {
        guard let value, value >= 0 else { return "—" }
        return value.formatted(.number.locale(locale))
    }

    private func metric(_ key: String, value: String?) -> some View {
        LabeledContent(translate(key), value: value ?? translate("Unavailable"))
    }

    private func rate(_ value: Double?) -> String? {
        value.map { StatisticsPresentation.number($0, locale: locale) + " " + translate("B/s") }
    }
}
