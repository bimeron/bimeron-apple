import BimeronDaemon
import BimeronModel
import Foundation
@preconcurrency import NetworkExtension

/// Owns only this app's VPN configuration; other VPNs are never stopped here.
@MainActor final class PacketTunnelController {
    private let providerID: String
    private var manager: NETunnelProviderManager?
    private(set) var state: LifecycleState = .unknown
    private(set) var reachable = false
    private(set) var profileName: String?
    private(set) var reason: String?
    var active: Bool { [.starting, .connecting, .connected, .reconnecting, .stopping].contains(state) }

    init(bundleID: String) { providerID = bundleID + ".packet" }

    static func displayName(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.rangeOfCharacter(from: .controlCharacters) != nil ? "Bimeron" : name
    }

    static func profile(at file: URL) throws -> (data: Data, name: String) {
        var document = try ConfigDocument(data: ConfigDocument.readLimited(file))
        try document.inlineFile(relativeTo: file)
        try document.validateLocally()
        guard document.mode == "vpn",
              document.value("Interface", "KillSwitch")?.lowercased() != "true",
              !document.hasSection("IKEv2") else { throw CocoaError(.featureUnsupported) }
        return (Data(document.text.utf8), displayName(document.name))
    }

    func refresh() async throws {
        reachable = false
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        let matches = managers.filter {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        }
        guard matches.count <= 1 else { throw CocoaError(.validationMultipleErrors) }
        manager = matches.first
        reachable = true
        state = Self.lifecycle(manager?.connection.status ?? .disconnected)
        profileName = manager?.localizedDescription
        if state == .stopped, let connection = manager?.connection {
            do { try await connection.fetchLastDisconnectError(); reason = nil }
            catch {
                state = .failed
                reason = "The system VPN session ended with an error. Try Start again."
            }
        }
    }

    static func lifecycle(_ status: NEVPNStatus) -> LifecycleState {
        switch status {
        case .invalid, .disconnected: .stopped
        case .connecting: .connecting
        case .connected: .connected
        case .reasserting: .reconnecting
        case .disconnecting: .stopping
        @unknown default: .unknown
        }
    }

    func start(file: URL) async throws {
        try await refresh()
        guard !active else { throw NEVPNError(.configurationInvalid) }
        let profile = try Self.profile(at: file)
        let manager = manager ?? NETunnelProviderManager()
        let oldID = (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["profile_id"] as? String
        let id = UUID().uuidString
        try PacketTunnelProfileStore.write(id, profile.data)
        let configuration = NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = providerID
        configuration.serverAddress = "Bimeron"
        configuration.providerConfiguration = ["profile_id": id]
        manager.protocolConfiguration = configuration
        manager.localizedDescription = profile.name
        manager.isEnabled = true
        do {
            do { try await manager.saveToPreferences() }
            catch {
                guard profile.name != "Bimeron" else { throw error }
                manager.localizedDescription = "Bimeron"
                try await manager.saveToPreferences()
            }
        } catch {
            PacketTunnelProfileStore.remove(id)
            throw error
        }
        if let oldID { PacketTunnelProfileStore.remove(oldID) }
        // Reload the saved configuration before starting, as required by NE.
        try await manager.loadFromPreferences()
        self.manager = manager
        guard let session = manager.connection as? NETunnelProviderSession else { throw NEVPNError(.configurationInvalid) }
        try session.startTunnel(options: ["profile_data": profile.data as NSData])
        state = .connecting
        profileName = manager.localizedDescription
        reason = nil
    }

    func stop() async throws {
        try await refresh()
        manager?.connection.stopVPNTunnel()
        if active { state = .stopping }
    }

    func status() async throws -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession, session.status == .connected else { return nil }
        // A provider that exits without replying must not stall the GUI monitor.
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let timeout = Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard !resumed else { return }
                resumed = true
                continuation.resume(throwing: CocoaError(.xpcConnectionInterrupted))
            }
            do {
                try session.sendProviderMessage(Data("status".utf8)) { data in
                    Task { @MainActor in
                        guard !resumed else { return }
                        resumed = true
                        timeout.cancel()
                        continuation.resume(returning: data)
                    }
                }
            } catch {
                resumed = true
                timeout.cancel()
                continuation.resume(throwing: error)
            }
        }
    }
}
