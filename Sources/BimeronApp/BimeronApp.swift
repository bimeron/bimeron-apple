import SwiftUI

@main struct BimeronApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    private var model: AppModel { appDelegate.model }

    private func show(_ page: Page) {
        guard !model.presentingSheet else { return }
        model.page = page
        openWindow(id: "main")
        NSApp.activate()
    }

    private func showPendingNotice() {
        AppDelegate.showPendingNotice(model: model) {
            openWindow(id: "main")
            NSApp.activate()
        }
    }

    var body: some Scene {
        Window(model.t("Bimeron"), id: "main") {
            MainWindow(model: model, quit: { NSApp.terminate(nil) },
                       providerPromptChannel: model.connection.providerPromptChannel,
                       diagnosticsSession: model.connection.providerDiagnosticsSession,
                       providerLatency: model.connection.providerLatency)
                .frame(minWidth: 720, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 855, height: 632)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(model.t("Settings")) { show(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button(model.t("Profiles")) { show(.profiles) }
                    .keyboardShortcut("1", modifiers: .command)
                Button(model.t("Settings")) { show(.settings) }
                    .keyboardShortcut("2", modifiers: .command)
                Button(model.t("Log")) { show(.log) }
                    .keyboardShortcut("3", modifiers: .command)
                Button(model.t("About")) { show(.about) }
                    .keyboardShortcut("4", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            Image(nsImage: MenuBarStatusIcon.image(for: model.menuBarBadge))
                .accessibilityLabel(model.menuBarStatusLabel)
                .help(model.menuBarTooltip)
                .onChange(of: model.pendingNotificationPage, initial: true) { _, _ in
                    showPendingNotice()
                }
                .onChange(of: model.presentingSheet) { _, _ in
                    showPendingNotice()
                }
        }
    }
}


@MainActor enum MenuBarStatusIcon {
    enum Badge: Equatable, Sendable {
        case none, connected, failed
    }

    private static let base: NSImage = {
        let image = NSImage(contentsOf: Bundle.bimeronResources.url(forResource: "menu-disconnected-44", withExtension: "png")!)!
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    private static let connected: NSImage = {
        let image = NSImage(contentsOf: Bundle.bimeronResources.url(forResource: "menu-connected-44", withExtension: "png")!)!
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    private static let failed = marked(.failed)

    static func image(for badge: Badge) -> NSImage {
        switch badge {
        case .none: base
        case .connected: connected
        case .failed: failed
        }
    }

    private static func marked(_ badge: Badge) -> NSImage {
        let base = Self.base
        let image = NSImage(size: NSSize(width: 28, height: 18), flipped: false) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size))
            let path = NSBezierPath()
            path.lineWidth = 1.65
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            if badge == .connected {
                path.move(to: NSPoint(x: 19.5, y: 8.5))
                path.line(to: NSPoint(x: 22, y: 6))
                path.line(to: NSPoint(x: 26.5, y: 12))
            } else {
                path.move(to: NSPoint(x: 23, y: 12.5))
                path.line(to: NSPoint(x: 23, y: 8))
            }
            NSColor.black.set()
            path.stroke()
            if badge == .failed {
                NSBezierPath(ovalIn: NSRect(x: 22.1, y: 4.7, width: 1.8, height: 1.8)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
