import Foundation

/// Owned by the application so window recreation cannot replay launch intent.
@MainActor final class LaunchCoordinator {
    let services = LaunchServices()
    let recovery = RecoveryPresentation()
    private let launch: LaunchPolicy

    init(preferences: LaunchPreferences) {
        launch = LaunchPolicy(preferences)
    }

    /// The caller obtains the current A02 action and performs it in this same actor turn.
    func observeLaunch(tunnel: LaunchPolicy.Tunnel, eligible: Set<UUID>?, online: Bool, awake: Bool,
                       canConnectWithoutSwitching: (UUID) -> Bool, connect: (UUID) -> Void) {
        launch.evaluate(tunnel: tunnel, eligible: eligible, online: online, awake: awake) { id in
            launch.commit(id, canConnectWithoutSwitching: canConnectWithoutSwitching, perform: connect)
        }
    }

    func beforeManualCommand() {
        launch.cancel()
    }

    func beforeStop() {
        beforeManualCommand()
        bind(nil)
    }

    func bind(_ attempt: CoreAttempt?) {
        services.bind(attempt)
        recovery.bind(attempt)
    }
}
