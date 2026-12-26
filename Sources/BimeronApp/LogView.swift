import AppKit
import SwiftUI

struct LogView: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var exportSnapshot: DiagnosticSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(model.t("Log"))
                .font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 27)
            Toggle(model.t("Keep previous entries"), isOn: $model.keepPreviousLogEntries)
            Group {
                if model.log.isEmpty {
                    ContentUnavailableView(model.t("No entries yet"), systemImage: "text.alignleft")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LogTextView(text: displayedText, label: model.t("Log"))
                }
            }
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppPalette.border(colorScheme)))
            HStack(spacing: 8) {
                Button(model.t("Save log…")) { exportSnapshot = snapshotForExport() }
                Button(model.t("Clear"), action: clear)
            }
            .buttonStyle(LogOutlineButtonStyle())
            .disabled(model.log.isEmpty)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 25)
        .background(AppPalette.canvas(colorScheme))
        .sheet(item: $exportSnapshot) { snapshot in
            DiagnosticExportView(model: model, snapshot: snapshot, format: .eventLog)
        }
    }

    var displayedText: String {
        let locale = Locale(identifier: model.language)
        return model.log.map { entry in
            "[\(entry.displayedTime(locale: locale))] [\(entry.displayedSource(translate: model.t))] \(entry.displayedMessage(translate: model.t))"
        }.joined(separator: "\n")
    }

    func snapshotForExport() -> DiagnosticSnapshot? {
        guard !model.log.isEmpty else { return nil }
        return model.diagnosticSnapshot()
    }

    func clear() {
        model.clearLog()
    }
}

struct LogTextView: NSViewRepresentable {
    let text: String
    let label: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.textContainerInset = NSSize(width: 7, height: 12)
        view.textContainer?.widthTracksTextView = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.setAccessibilityLabel(label)
        updateText(in: view)
    }

    func updateText(in view: NSTextView) {
        let previous = view.string
        guard previous != text else { return }
        let selection = view.selectedRanges
        view.string = text
        if text.hasPrefix(previous) { view.selectedRanges = selection }
    }
}

struct LogOutlineButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AppPalette.border(colorScheme)))
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
