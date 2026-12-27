import Foundation

/// Quit policy is independent of AppKit; Stop must include observed cleanup.
enum QuitDecision {
    enum Choice { case disconnect, keepRunning, cancel }
    enum Outcome: Equatable { case terminate, stayOpen, error(String) }

    static func needsConfirmation(reachable: Bool, active: Bool) -> Bool {
        reachable && active
    }

    @MainActor static func prepare(using command: TunnelCommand, deadline: ContinuousClock.Instant,
                                   refresh: @escaping @MainActor () async throws -> Void) async -> Bool {
        do {
            try await command.run(until: deadline, readOnly: true, operation: refresh)
            return true
        } catch {
            return false
        }
    }

    static func canRetryStop(expected: TunnelStopTarget?, current: TunnelStopTarget?,
                             ready: Bool, recoveryReason: String? = nil,
                             now: ContinuousClock.Instant, deadline: ContinuousClock.Instant) -> Bool {
        // A Stop failure can leave the original tunnel active. Other recovery states need explicit recovery.
        let mayRepeat = recoveryReason == nil || recoveryReason == QuitStopFailure.stopFailedKey
        return mayRepeat && ready && now < deadline && expected?.identity != nil && current == expected
    }

    @MainActor static func resolve(_ choice: Choice, stop: () async -> String?) async -> Outcome {
        switch choice {
        case .keepRunning: return .terminate
        case .cancel: return .stayOpen
        case .disconnect:
            if let error = await stop() { return .error(error) }
            return .terminate
        }
    }
}


enum QuitStopFailure: Equatable {
    case preparationTimedOut, stopTimedOut, cleanupUnconfirmed, targetChanged, stopPending, stopFailed

    static let stopFailedKey = "Core could not finish stopping the connection. Check the failure reason and connection status."

    init(stopError: String, recoveryReason: String? = nil) {
        switch (stopError, recoveryReason) {
        case ("VPN could not be stopped in time. The app will stay open.", _):
            self = .stopTimedOut
        case ("The connection changed before the request completed. Check its current status and try again.", _):
            self = .targetChanged
        case (_, "The VPN operation has an unknown outcome. Reopen Bimeron if it does not finish."):
            self = .stopPending
        case (_, "VPN cleanup could not be confirmed."):
            self = .cleanupUnconfirmed
        case (Self.stopFailedKey, _):
            self = .stopFailed
        default:
            self = .cleanupUnconfirmed
        }
    }

    var details: [String] {
        let reason: String
        switch self {
        case .preparationTimedOut: reason = "The app timed out while checking the VPN before stopping."
        case .stopTimedOut: reason = "The app timed out while waiting for the VPN to stop."
        case .targetChanged: reason = "The connection changed before the request completed. Check its current status and try again."
        case .stopPending: reason = "The VPN operation has an unknown outcome. Reopen Bimeron if it does not finish."
        case .stopFailed: reason = Self.stopFailedKey
        case .cleanupUnconfirmed: reason = "The app could not confirm that the VPN stopped and its network settings were cleaned up."
        }
        return [reason, "Cleanup status: unverified.",
                "Check VPN status in Bimeron, then retry Quit when ready."]
    }
}
