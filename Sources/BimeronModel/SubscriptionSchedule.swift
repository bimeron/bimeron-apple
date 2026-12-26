import Foundation

public struct SubscriptionSchedule: Codable, Equatable, Sendable {
    public enum Interval: Int, Codable, CaseIterable, Sendable {
        case manual = 0, hourly = 1, sixHours = 6, daily = 24
    }

    public private(set) var interval: Interval = .manual
    public private(set) var nextAttempt: Date?
    public private(set) var needsReview = false
    private var retry = 0

    public init() {}

    public func isDue(at now: Date) -> Bool {
        guard !needsReview, interval != .manual, let nextAttempt else { return false }
        return nextAttempt <= now
    }

    public mutating func change(to interval: Interval, at now: Date) {
        self.interval = interval
        retry = 0
        nextAttempt = interval == .manual || needsReview ? nil :
            now.addingTimeInterval(Double(interval.rawValue * 3600))
    }

    public mutating func succeeded(at now: Date) {
        needsReview = false
        change(to: interval, at: now)
    }

    public mutating func failed(_ failure: SubscriptionFailure, at now: Date) {
        if failure == .manualReview || failure == .denied {
            needsReview = true
            nextAttempt = nil
            return
        }
        guard interval != .manual, !needsReview else { return }
        if failure == .cancelled {
            change(to: interval, at: now)
            return
        }
        let minutes = [5, 15, 30, 60]
        retry = min(max(retry, 0), minutes.count - 1)
        nextAttempt = now.addingTimeInterval(Double(minutes[retry] * 60))
        retry += 1
    }
}

public struct SubscriptionMetadata: Codable, Equatable, Sendable {
    public let url: URL
    public var schedule: SubscriptionSchedule

    public init(url: URL, schedule: SubscriptionSchedule = .init()) throws {
        _ = try SubscriptionRoute(url)
        self.url = url
        self.schedule = schedule
    }
}
