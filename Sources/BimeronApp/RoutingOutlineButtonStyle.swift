import SwiftUI

struct RoutingOutlineButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let border = RoundedRectangle(cornerRadius: 5)
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(Color.primary)
            .background(configuration.isPressed ? AppPalette.canvas(colorScheme) : AppPalette.surface(colorScheme), in: border)
            .overlay { border.strokeBorder(Color.secondary.opacity(0.35)) }
            .contentShape(border)
            .opacity(isEnabled ? 1 : 0.45)
    }
}
