import Foundation
import Observation
@preconcurrency import SystemExtensions

@MainActor @Observable final class SystemTunnelActivation: NSObject, @preconcurrency OSSystemExtensionRequestDelegate {
    enum Phase: String {
        case install = "Move Bimeron to Applications and open it there."
        case checking = "Checking the VPN extension…"
        case required = "Enable the Bimeron network extension before connecting."
        case approval = "Allow the Bimeron network extension in System Settings, then return to Bimeron."
        case restart = "Restart your Mac to finish installing the VPN extension."
        case failed = "Could not enable the VPN extension. Check permissions in System Settings and try again."
        case ready = ""
    }

    private let identifier: String
    private let version: String
    private var pending: OSSystemExtensionRequest?
    private(set) var phase: Phase = .checking
    var canRequest: Bool { pending == nil && [.required, .failed, .approval].contains(phase) }

    init(bundle: Bundle) {
        identifier = (bundle.bundleIdentifier ?? "") + ".packet"
        version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        super.init()
        guard bundle.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath().path == "/Applications" else {
            phase = .install
            return
        }
        submit(.propertiesRequest(forExtensionWithIdentifier: identifier, queue: .main))
    }

    func activate() {
        guard canRequest else { return }
        phase = .checking
        submit(.activationRequest(forExtensionWithIdentifier: identifier, queue: .main))
    }

    private func submit(_ request: OSSystemExtensionRequest) {
        pending = request
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard pending === request else { return }
        pending = nil
        if properties.contains(where: { $0.isEnabled && !$0.isUninstalling && $0.bundleVersion == version }) {
            phase = .ready
        } else {
            phase = properties.contains(where: { $0.isAwaitingUserApproval }) ? .approval : .required
        }
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        pending === request && ext.bundleVersion == version &&
            existing.bundleVersion.compare(version, options: .numeric) == .orderedAscending ? .replace : .cancel
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        if pending === request { phase = .approval }
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard pending === request else { return }
        pending = nil
        phase = result == .completed ? .ready : .restart
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        guard pending === request else { return }
        pending = nil
        phase = .failed
    }
}
