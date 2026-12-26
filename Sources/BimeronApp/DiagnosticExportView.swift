import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticExportView: View {
    let model: AppModel
    let snapshot: DiagnosticSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var includeFreeText = false
    @State private var showExporter = false
    var format: DiagnosticSnapshot.Format = .diagnostics
    @State private var failed = false

    var body: some View {
        let preview = snapshot.text(includeFreeText: includeFreeText, format: format)
        VStack(alignment: .leading, spacing: 14) {
            Text(model.t(format == .eventLog ? "Save log…" : "Review diagnostics export"))
                .font(format == .eventLog ? .title2.weight(.semibold) : .title2)
                .accessibilityAddTraits(.isHeader)
            Text(model.t("Only the preview below will be saved. Nothing is sent over the network."))
            Toggle(model.t("Include raw Core and user text"), isOn: $includeFreeText)
                .disabled(showExporter)
            Text(model.t("Raw text may contain passwords, keys, links, paths, or other sensitive data. Review it before saving; no redaction is performed."))
                .foregroundStyle(.secondary)
            previewPane(preview)
            if failed { Text(model.t("File operation failed")).foregroundStyle(.red) }
            if format == .eventLog {
                actions(preview).buttonStyle(LogOutlineButtonStyle())
            } else {
                actions(preview)
            }
        }
        .padding(24)
        .frame(width: 660, height: 520)
    }

    private func previewPane(_ preview: String) -> some View {
        ScrollView {
            Text(verbatim: preview)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(format == .eventLog ? 12 : 0)
        .frame(minHeight: 240)
        .background {
            if format == .eventLog {
                RoundedRectangle(cornerRadius: 8).fill(AppPalette.surface(colorScheme))
            }
        }
        .overlay {
            if format == .eventLog {
                RoundedRectangle(cornerRadius: 8).strokeBorder(AppPalette.border(colorScheme))
                    .allowsHitTesting(false)
            }
        }
    }

    private func actions(_ preview: String) -> some View {
        HStack(spacing: 8) {
            Button(model.t("Cancel")) { dismiss() }
            Spacer()
            Button(model.t("Save reviewed snapshot…")) { save(preview) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save(_ preview: String) {
        showExporter = true
        defer { showExporter = false }
        let outcome = Self.saveReviewed(preview, destination: {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = format == .eventLog ? "Bimeron-log.txt" : "Bimeron-diagnostics.txt"
            return panel.runModal() == .OK ? panel.url : nil
        }, writer: Self.write)
        failed = outcome == .failed
        if outcome == .saved { dismiss() }
    }

    enum SaveOutcome { case cancelled, saved, failed }

    static func saveReviewed(_ preview: String, destination: () -> URL?,
                             writer: (String, URL) throws -> Void) -> SaveOutcome {
        guard let url = destination() else { return .cancelled }
        do {
            try writer(preview, url)
            return .saved
        } catch {
            return reportableExportFailure(error) == nil ? .cancelled : .failed
        }
    }

    static func write(_ preview: String, to url: URL) throws {
        try Data(preview.utf8).write(to: url, options: .atomic)
    }

    static func reportableExportFailure(_ error: Error) -> CocoaError? {
        let failure = error as NSError
        guard !(error is CancellationError),
              !(failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError) else {
            return nil
        }
        // Export errors must not send destination paths or arbitrary error details into history.
        return CocoaError(.fileWriteUnknown)
    }
}
