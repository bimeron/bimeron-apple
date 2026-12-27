import BimeronModel
import SwiftUI

@MainActor @Observable final class SubscriptionConsent {
    private(set) var from = ""
    private(set) var to = ""
    @ObservationIgnored private var reply: CheckedContinuation<Bool, Never>?
    private(set) var pending = false

    func ask(from: String, to: String) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, reply == nil else {
                    continuation.resume(returning: false)
                    return
                }
                self.from = from
                self.to = to
                reply = continuation
                pending = true
            }
        } onCancel: {
            Task { @MainActor in self.resolve(false) }
        }
    }

    func resolve(_ approved: Bool) {
        let continuation = reply
        reply = nil
        pending = false
        continuation?.resume(returning: approved)
    }
}

struct SubscriptionTransferStatus: View {
    let model: AppModel
    let received: Int
    let total: Int?
    let consent: SubscriptionConsent
    var title = "Downloading subscription"
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SubscriptionDialogHeader(title: model.t(title))
            VStack(alignment: .leading, spacing: 10) {
                if let total, total > 0 {
                    ProgressView(value: Double(min(received, total)), total: Double(total))
                } else {
                    ProgressView()
                }
                if consent.pending {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(consent.from)
                        Text(consent.to)
                    }
                    .textSelection(.enabled)
                    HStack {
                        Button(model.t("Deny redirect")) { consent.resolve(false) }
                        Button(model.t("Allow redirect")) { consent.resolve(true) }
                    }
                }
                HStack {
                    Spacer()
                    Button(model.t("Cancel"), action: cancel)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(16)
        }
        .buttonStyle(SubscriptionOutlineButtonStyle())
        .frame(maxWidth: 442)
    }
}

struct SubscriptionDialogHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(AppPalette.canvas(colorScheme))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(AppPalette.border(colorScheme))
                    .frame(height: 1)
            }
            .accessibilityAddTraits(.isHeader)
    }
}

struct SubscriptionMessage: View {
    let text: String
    var warning = false

    var body: some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
            .foregroundStyle(warning ? Color.red : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SubscriptionOutlineButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(configuration.isPressed ? AppPalette.canvas(colorScheme) : AppPalette.surface(colorScheme), in: shape)
            .overlay(shape.strokeBorder(AppPalette.border(colorScheme)))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.55)
    }
}
