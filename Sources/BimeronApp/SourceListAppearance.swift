import SwiftUI

struct SourceListLabel: View {
    let title: String
    let subtitle: String
    var warning = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "circle.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(warning ? Color.red : Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 18)
        .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct SourceListBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    let selected: Bool
    var groupHeader = false

    var body: some View {
        if selected || groupHeader {
            let fill = colorScheme == .dark
                ? AppPalette.surface(colorScheme)
                : Color(red: 228 / 255, green: 237 / 255, blue: 1)
            fill
                .overlay {
                    if colorScheme == .dark { AppPalette.blue.opacity(0.20) }
                }
                .overlay(alignment: .leading) {
                    if selected { Rectangle().fill(AppPalette.blue).frame(width: 3) }
                }
        } else {
            Color.clear
        }
    }
}

struct SourceListIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(AppPalette.blue)
            .frame(width: 30, height: 30)
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AppPalette.border(colorScheme)))
            .contentShape(Rectangle())
    }
}

struct SourceListHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.headline)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets())
            .listRowBackground(SourceListBackground(selected: false, groupHeader: true))
            .selectionDisabled()
    }
}
