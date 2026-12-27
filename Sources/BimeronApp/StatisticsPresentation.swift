import BimeronStatistics
import Foundation

/// A read-only projection; the caller owns identity confirmation and clock advancement.
struct StatisticsPresentation {
    let totals: ConnectionStatistics.Counters?
    let rate: ConnectionStatistics.Rate?
    let history: [ConnectionStatistics.Sample]

    init(snapshot: ConnectionStatistics?) {
        history = snapshot?.history ?? []
        guard let snapshot, snapshot.token != nil, !snapshot.needsResync,
              let latest = snapshot.latest else {
            totals = nil
            rate = nil
            return
        }
        totals = latest.counters
        rate = snapshot.status == .connected ? latest.rate : nil
    }

    func compactTraffic(connected: Bool, locale: Locale) -> String {
        guard connected else {
            let zero = Self.bytes(0, locale: locale)
            return "↓ \(zero)   ↑ \(zero)"
        }
        guard let totals else { return "↓ —   ↑ —" }
        func value(_ bytes: Int64) -> String { Self.bytes(bytes, locale: locale) }
        return "↓ \(value(totals.bytesDown))   ↑ \(value(totals.bytesUp))"
    }

    static func latency(_ state: EndpointLatency.State, locale: Locale) -> String? {
        switch state {
        case .unavailable, .pending: return nil
        case .measured(let duration):
            let unit = locale.language.languageCode?.identifier == "ru" ? "мс" : "ms"
            return number(duration / .milliseconds(1), locale: locale) + " " + unit
        }
    }

    static func bytes(_ value: Int64, locale: Locale) -> String {
        if value == 0 { return locale.language.languageCode?.identifier == "ru" ? "0 Б" : "0 B" }
        return value.formatted(.byteCount(style: .file).locale(locale))
    }

    static func number(_ value: Double, locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
    }

    static func elapsed(_ duration: Duration, locale: Locale) -> String {
        let parts = duration.components
        return number(Double(parts.seconds) + Double(parts.attoseconds) / 1e18, locale: locale)
    }
}
