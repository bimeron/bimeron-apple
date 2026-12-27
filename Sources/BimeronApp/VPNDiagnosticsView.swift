import AppKit
import SwiftUI

private struct VPNDiagnosticsSheetWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var vpnDiagnosticsSheetWidth: CGFloat? {
        get { self[VPNDiagnosticsSheetWidthKey.self] }
        set { self[VPNDiagnosticsSheetWidthKey.self] = newValue }
    }
}

enum VPNDiagnosticsTab: String, CaseIterable {
    case check = "Check"
    case details = "Details"
    case statistics = "Statistics"
}

private struct VPNDiagnosticsButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 29)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .background(isEnabled && !configuration.isPressed ? AppPalette.surface(colorScheme) : AppPalette.canvas(colorScheme), in: shape)
            .overlay {
                shape.strokeBorder(AppPalette.border(colorScheme))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

private struct VPNDiagnosticsColumns: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label
                .frame(width: 166, alignment: .leading)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct VPNDiagnosticsTabs<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: VPNDiagnosticsTab
    let translate: (String) -> String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Text(translate("Diagnostics"))
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(AppPalette.canvas(colorScheme))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(AppPalette.border(colorScheme)).frame(height: 1)
                }
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 4) {
                ForEach(VPNDiagnosticsTab.allCases, id: \.self) { tab in
                    Button { selection = tab } label: {
                        Text(translate(tab.rawValue))
                            .fontWeight(selection == tab ? .semibold : .regular)
                            .foregroundStyle(selection == tab ? AppPalette.blue : Color.primary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                if selection == tab {
                                    Rectangle().fill(AppPalette.blue).frame(height: 2)
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(false)
                    .accessibilityAddTraits(selection == tab ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .background(alignment: .bottom) {
                Rectangle().fill(AppPalette.border(colorScheme)).frame(height: 1)
            }
            .padding(.horizontal, 13)
            .padding(.top, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(translate("Diagnostics"))
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct VPNDiagnosticsView<Statistics: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let model: VPNDiagnostics
    let recovery: VPNRecovery?
    let statistics: Statistics
    let openSettings: (() -> Void)?
    let translate: (String) -> String
    @State var selectedTab: VPNDiagnosticsTab = .check
    @State private var confirming = false
    @Environment(\.vpnDiagnosticsSheetWidth) private var sheetWidth
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            VPNDiagnosticsTabs(selection: $selectedTab, translate: translate) {
                switch selectedTab {
                case .check: check
                case .details:
                    VPNDiagnosticsReportView(text: model.text, problem: model.problem, translate: translate)
                case .statistics:
                    statistics
                        .labeledContentStyle(VPNDiagnosticsColumns())
                        .padding(.top, 12)
                        .padding(.horizontal, 15)
                }
            }
            HStack {
                Spacer()
                Button(translate(model.job?.phase.active == true ? "Run in background" : "Close")) {
                    dismiss()
                }
            }
            .buttonStyle(VPNDiagnosticsButtonStyle())
            .padding(.horizontal, 15)
            .padding(.bottom, 14)
        }
        .frame(minWidth: 520, idealWidth: 620, maxWidth: 620, minHeight: 390)
        .frame(width: sheetWidth)
        .background(AppPalette.surface(colorScheme))
        .task { await model.refresh() }
        .task(id: model.job?.phase.active == true) {
            while model.job?.phase.active == true && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled && model.available { await model.refresh() }
            }
        }
        .alert(translate("Clean up this tunnel?"), isPresented: $confirming) {
            Button(translate("Cancel"), role: .cancel) { recovery?.cancel() }
            Button(translate("Clean up"), role: .destructive) { Task { await recovery?.confirm() } }
        } message: {
            Text(translate("Remove residual network settings for this VPN attempt. Network access may change."))
        }
    }

    private var check: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = model.problem {
                Text(translate(problem))
                Button(translate("Retry")) { Task { await model.refresh() } }
            } else if let job = model.job {
                Text(translate(job.kind.rawValue) + " — " + translate(job.phase.rawValue))
                    .font(.headline)
                if job.phase.active {
                    if let progress = job.progress, progress.isFinite {
                        let value = min(1, max(0, progress))
                        ProgressView(value: value) {
                            Text(value, format: .percent.precision(.fractionLength(0)))
                        }
                    } else {
                        ProgressView()
                    }
                }
                if !job.outcomes.isEmpty {
                    ScrollView {
                        Text(job.outcomes.map {
                            $0 == .timeout ? translate("DNS timeout") : translate("DNS") + ": " + translate($0.rawValue)
                        }.joined(separator: " · "))
                    }
                }
            }
            Spacer()
            if model.job?.phase.active == true, model.supportsStop {
                Button(translate("Stop")) { Task { await model.stop() } }
                    .disabled(!model.canStop)
            } else if model.job?.phase.active != true {
                ViewThatFits(in: .horizontal) {
                    HStack { startButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { startButtons }
                }
            }
            if recovery != nil || openSettings != nil {
                Divider()
                if model.job?.phase.active != true, let message = recovery?.message {
                    Text(translate(message))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if model.job?.phase.active != true, let recovery {
                        Button(translate("Check recovery options")) {
                            Task {
                                await recovery.inspect()
                                confirming = recovery.pending != nil
                            }
                        }
                        .disabled(recovery.busy)
                    }
                    if let openSettings {
                        Button(translate("System Settings"), action: openSettings)
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 15)
        .buttonStyle(VPNDiagnosticsButtonStyle())
    }

    private var startButtons: some View {
        ForEach(model.supportedChecks, id: \.self) { kind in
            Button {
                Task { await model.start(kind) }
            } label: {
                Text(translate(kind.rawValue))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!model.canStart)
        }
    }

}

@MainActor struct VPNDiagnosticsSession {
    let model: VPNDiagnostics
    let recovery: VPNRecovery?
    let openSettings: (() -> Void)?
}

struct VPNDiagnosticsSnapshotView<Statistics: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let snapshot: () async throws -> Data?
    let statistics: Statistics
    let translate: (String) -> String
    var session: VPNDiagnosticsSession? = nil
    @Environment(\.vpnDiagnosticsSheetWidth) private var sheetWidth
    @Environment(\.dismiss) private var dismiss
    @State var selectedTab: VPNDiagnosticsTab = .check
    @State var report = VPNDiagnosticsSnapshotState()

    var body: some View {
        if let session {
            VPNDiagnosticsView(model: session.model, recovery: session.recovery, statistics: statistics,
                               openSettings: session.openSettings, translate: translate, selectedTab: selectedTab)
        } else {
            snapshotBody
        }
    }

    private var snapshotBody: some View {
        VStack(spacing: 10) {
            VPNDiagnosticsTabs(selection: $selectedTab, translate: translate) {
                switch selectedTab {
                case .check:
                    VStack(alignment: .leading, spacing: 12) {
                        if report.reading { ProgressView() }
                        Text(report.problem.map(translate) ?? report.text)
                        Button(translate(report.problem == nil ? "Refresh" : "Retry")) {
                            Task { await report.refresh(snapshot, translate: translate) }
                        }
                        .disabled(report.reading)
                        Divider()
                        DiagnosticsRecoveryView(snapshot: report.recovery, translate: translate)
                            .labeledContentStyle(VPNDiagnosticsColumns())
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 15)
                    .buttonStyle(VPNDiagnosticsButtonStyle())
                case .details:
                    VPNDiagnosticsReportView(text: report.text, problem: report.problem, translate: translate)
                case .statistics:
                    statistics
                        .labeledContentStyle(VPNDiagnosticsColumns())
                        .padding(.top, 12)
                        .padding(.horizontal, 15)
                }
            }
            Button(translate("Close")) { dismiss() }
                .buttonStyle(VPNDiagnosticsButtonStyle())
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 15)
                .padding(.bottom, 14)
        }
        .frame(minWidth: 520, idealWidth: 620, maxWidth: 620, minHeight: 390)
        .frame(width: sheetWidth)
        .background(AppPalette.surface(colorScheme))
        .task { await report.refresh(snapshot, translate: translate) }
    }

}

@MainActor @Observable final class VPNDiagnosticsSnapshotState {
    private(set) var text = ""
    private(set) var problem: String?
    private(set) var reading = false
    private(set) var recovery = DiagnosticsRecoverySnapshot()

    func refresh(_ snapshot: () async throws -> Data?, translate: (String) -> String) async {
        guard !reading else { return }
        reading = true
        recovery = DiagnosticsRecoverySnapshot()
        defer { reading = false }
        do {
            let data = try await snapshot()
            try Task.checkCancellation()
            text = try VPNDiagnosticsSnapshot.report(from: data, translate: translate)
            problem = nil
            recovery = DiagnosticsRecoverySnapshot(vpn: .connected)
        } catch {
            problem = "Diagnostics are unavailable for this connection."
        }
    }
}

@MainActor @Observable final class VPNDiagnosticsExportState {
    private(set) var failed = false

    func save(_ visibleText: String, chooseDestination: () -> URL?,
              write: @escaping (String, URL) throws -> Void) {
        guard !visibleText.isEmpty, let destination = chooseDestination() else { return }
        export(visibleText) { try write($0, destination) }
    }

    func export(_ text: String, write: ((String) throws -> Void)?) {
        guard !text.isEmpty, let write else { return }
        do {
            try write(text)
            failed = false
        } catch {
            failed = true
        }
    }
}

struct VPNDiagnosticsReportView: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    let problem: String?
    let translate: (String) -> String
    @State var exportState = VPNDiagnosticsExportState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem { Text(translate(problem)) }
            ScrollView {
                Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(AppPalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(AppPalette.border(colorScheme)))
            if exportState.failed { Text(translate("Export failed. Try again.")) }
            HStack(spacing: 6) {
                Button {
                    exportState.export(text) { visible in
                        NSPasteboard.general.clearContents()
                        guard NSPasteboard.general.setString(visible, forType: .string) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                    }
                } label: {
                    Text(translate("Copy")).frame(maxWidth: .infinity)
                }
                Button {
                    exportState.save(text, chooseDestination: {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "Diagnostics.txt"
                        return panel.runModal() == .OK ? panel.url : nil
                    }, write: { visible, url in
                        try visible.write(to: url, atomically: true, encoding: .utf8)
                    })
                } label: {
                    Text(translate("Save as…")).frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(VPNDiagnosticsButtonStyle())
            .disabled(text.isEmpty)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 15)
    }
}
