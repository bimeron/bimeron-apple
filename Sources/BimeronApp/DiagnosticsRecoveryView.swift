import SwiftUI

struct DiagnosticsRecoverySnapshot: Equatable {
    enum VPN: String { case connected = "Core: connected", reconnecting = "Core: reconnecting", stopped = "Not connected" }
    enum DNS: String { case tunnel = "DNS uses the tunnel", outsideTunnel = "DNS uses a route outside the tunnel" }
    enum Protection: String { case active = "Protection active", inactive = "Protection inactive" }

    var vpn: VPN?
    var dns: DNS?
    var protection: Protection?

    func rows(translate: (String) -> String) -> [String] {
        [vpn?.rawValue, dns?.rawValue, protection?.rawValue]
            .map { translate($0 ?? "Recovery status unknown") }
    }
}

struct DiagnosticsRecoveryAction {
    /// The caller validates the displayed target against the current owner at dispatch.
    let isCurrent: @MainActor () -> Bool
    let run: @MainActor () async -> Void

    @MainActor func perform() async {
        guard isCurrent() else { return }
        await run()
    }
}

struct DiagnosticsRecoveryView: View {
    let snapshot: DiagnosticsRecoverySnapshot
    let translate: (String) -> String
    var check: DiagnosticsRecoveryAction?
    var retry: DiagnosticsRecoveryAction?
    @State private var running = false

    var body: some View {
        let values = snapshot.rows(translate: translate)
        VStack(alignment: .leading, spacing: 10) {
            Text(translate("VPN recovery"))
                .font(.headline)
            LabeledContent(translate("VPN"), value: values[0])
            LabeledContent(translate("System DNS"), value: values[1])
            LabeledContent(translate("Protection"), value: values[2])
            DisclosureGroup(translate("Technical details")) {
                Text(translate("These observations do not establish whether internet access works."))
                    .foregroundStyle(.secondary)
            }
            if check != nil || retry != nil {
                HStack {
                    if let check {
                        Button(translate("Check now")) { dispatch(check) }
                            .disabled(running || !check.isCurrent())
                    }
                    if let retry {
                        Button(translate("Retry Now")) { dispatch(retry) }
                            .disabled(running || !retry.isCurrent())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dispatch(_ action: DiagnosticsRecoveryAction) {
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            await action.perform()
        }
    }
}
