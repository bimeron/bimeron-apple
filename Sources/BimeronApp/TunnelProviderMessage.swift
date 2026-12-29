import Foundation

@MainActor enum TunnelProviderMessage {
    @MainActor private final class ReplyState { var resumed = false }
    static func read(until deadline: ContinuousClock.Instant,
                     send: (@escaping @Sendable (Data?) -> Void) throws -> Void) async throws -> Data? {
        // A provider that exits without replying must not stall the GUI monitor.
        let state = ReplyState()
        return try await withCheckedThrowingContinuation { continuation in
            let timeout = Task { @MainActor in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !state.resumed else { return }
                state.resumed = true
                continuation.resume(throwing: CocoaError(.xpcConnectionInterrupted))
            }
            do {
                try send { data in
                    Task { @MainActor in
                        guard !state.resumed else { return }
                        state.resumed = true
                        timeout.cancel()
                        continuation.resume(returning: data)
                    }
                }
            } catch {
                state.resumed = true
                timeout.cancel()
                continuation.resume(throwing: error)
            }
        }
    }
}
