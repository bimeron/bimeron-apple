import AppKit

extension AppModel {
    func confirmVPNRecovery() async {
        await confirmVPNRecovery(current: {
            self.connection.busy ? nil : self.connection.stopTarget
        }, refresh: {
            await self.connection.refresh()
        }, confirm: {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = self.t("Recover this VPN tunnel?")
            alert.informativeText = VPNRecoveryExplanation.lines(for: self.recoveryReasonKey)
                .map(self.t).joined(separator: "\n\n")
            alert.addButton(withTitle: self.t("Recover VPN"))
            let cancel = alert.addButton(withTitle: self.t("Cancel"))
            cancel.keyEquivalent = "\u{1b}"
            alert.buttons.first?.keyEquivalent = ""
            return alert.runModal() == .alertFirstButtonReturn
        })
    }

    func confirmVPNRecovery(current: () -> TunnelStopTarget?, refresh: () async -> Void,
                            confirm: () -> Bool) async {
        guard canRecover else { return }
        guard let expected = current() else {
            alertMessage = t("VPN recovery is unavailable because the current tunnel could not be verified.")
            return
        }
        await refresh()
        guard canRecover, current() == expected else {
            alertMessage = t("Tunnel status changed. Check again.")
            return
        }
        guard confirm() else { return }
        guard canRecover, current() == expected else {
            alertMessage = t("Tunnel status changed. Check again.")
            return
        }
        recoverVPN(expected: expected)
    }
}


enum VPNRecoveryExplanation {
    static func lines(for reason: String?) -> [String] {
        let explanation: String
        switch reason {
        case "Core: stopping; cleanup pending":
            explanation = "VPN cleanup is still pending."
        case "The VPN operation has an unknown outcome. Reopen Bimeron if it does not finish.":
            explanation = "The previous VPN operation has an unknown outcome."
        default:
            explanation = "VPN cleanup could not be confirmed."
        }
        return [
            explanation,
            "Recovery checks and may remove residual settings for this VPN attempt. Network access may change.",
            "Cancel leaves the tunnel unchanged."
        ]
    }
}
