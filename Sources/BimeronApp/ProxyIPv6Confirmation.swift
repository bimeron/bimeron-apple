import AppKit
import SwiftUI

struct ProxyIPv6Confirmation: View {
    @Environment(\.colorScheme) private var colorScheme
    let translate: (String) -> String
    let resolve: (Bool) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.13)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Text(translate("Change mode"))
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(AppPalette.canvas(colorScheme))
                    .accessibilityAddTraits(.isHeader)
                Divider()
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(AppPalette.blue)
                        .accessibilityHidden(true)
                    Text(translate("Local SOCKS5 requires you to enable IPv6. Apply the changes?"))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(14)
                HStack(spacing: 6) {
                    Spacer()
                    choice("Yes", keyEquivalent: "\r") { resolve(true) }
                    choice("No", keyEquivalent: "\u{1b}") { resolve(false) }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
            .frame(width: 465)
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 13))
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13).strokeBorder(AppPalette.border(colorScheme)).allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
            .accessibilityElement(children: .contain)
        }
    }
    private func choice(_ key: String, keyEquivalent: String, action: @escaping () -> Void) -> some View {
        let border = RoundedRectangle(cornerRadius: 6)
        return ProxyModeButton(title: translate(key), keyEquivalent: keyEquivalent, action: action)
            .frame(width: 44, height: 29)
            .background(AppPalette.surface(colorScheme), in: border)
            .overlay { border.strokeBorder(AppPalette.border(colorScheme)).allowsHitTesting(false) }
    }

}

private struct ProxyModeButton: NSViewRepresentable {
    let title: String
    let keyEquivalent: String
    let action: () -> Void

    func makeCoordinator() -> Action { Action() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Action.press))
        button.isBordered = false
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.title = title
        button.keyEquivalent = keyEquivalent
        button.setAccessibilityLabel(title)
    }

    @MainActor final class Action: NSObject {
        var action: (() -> Void)?

        @objc func press() { action?() }
    }
}
