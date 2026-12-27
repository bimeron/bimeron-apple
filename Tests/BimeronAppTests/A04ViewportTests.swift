import AppKit
import BimeronModel
import SwiftUI
import Testing
@testable import BimeronApp

#if DEBUG
@Test @MainActor func vmessShadowTLSSectionFitsAtScrollEnd() async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    var drafts = ProtocolDrafts(creationDocument: initial)
    var document = try drafts.select(.vmess, current: initial)
    _ = try EditorView.applyGeneratedField("Server", value: "example.invalid", drafts: &drafts, document: &document)
    _ = try EditorView.applyGeneratedField("ID", value: "123e4567-e89b-12d3-a456-426614174000",
                                           drafts: &drafts, document: &document)
    document.setShadowTLSEnabled(true)
    document.setShadowTLSValue("ServerName", "fixture.example.invalid")
    document.setShadowTLSValue("Password", "synthetic-password")

    for (name, width, height) in [("normal", 800.0, 600.0), ("minimum", 680.0, 520.0)] {
        let view = EditorView(model: model, profile: StoredProfile(document: document),
                              creating: true, initialTab: .upstream, initialDrafts: drafts, measureShadowTLS: true)
        try await withHiddenEditor(view, width: width, height: height) { host in
            let scroll = try #require(descendants(of: host, matching: NSScrollView.self).first {
                ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1
            })
            let content = try #require(scroll.documentView)
            let clip = scroll.contentView
            let original = clip.bounds.origin
            let initialDocumentRect = content.convert(content.bounds, to: clip)
            let bottom = clip.isFlipped ? initialDocumentRect.maxY - clip.bounds.height : initialDocumentRect.minY
            let destination = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: original.x, y: bottom),
                                                             size: clip.bounds.size)).origin
            try captureEditorViewport(host, name: "a04-88-vmess-\(name)-top")
            clip.scroll(to: destination)
            scroll.reflectScrolledClipView(clip)
            await layoutEditor(host)

            @MainActor func measure() throws -> (document: CGRect, visible: CGRect, field: CGRect, rows: [CGRect]) {
                let password = descendants(of: content, matching: NSTextField.self).first {
                    $0.isEditable && $0.stringValue == "synthetic-password"
                }
                let field = try #require(password)
                let rows = try ["header", "toggle", "sni", "password", "last-row"].map { name in
                    let identifier = NSUserInterfaceItemIdentifier("editor-shadowtls-" + name)
                    let boundary = descendants(of: content, matching: NSView.self).first {
                        $0.identifier == identifier && !$0.bounds.isEmpty
                    }
                    let marker = try #require(boundary, Comment(rawValue: name))
                    return marker.convert(marker.bounds, to: clip)
                }
                return (content.convert(content.bounds, to: clip), clip.bounds,
                        field.convert(field.bounds, to: clip), rows)
            }

            let scrolled = try measure()
            await layoutEditor(host)
            let (documentRect, visible, rect, rows) = try measure()
            for (before, after) in zip([scrolled.document, scrolled.visible, scrolled.field] + scrolled.rows,
                                       [documentRect, visible, rect] + rows) {
                #expect(abs(before.minX - after.minX) <= 1)
                #expect(abs(before.minY - after.minY) <= 1)
                #expect(abs(before.maxX - after.maxX) <= 1)
                #expect(abs(before.maxY - after.maxY) <= 1)
            }
            let documentEnd = clip.isFlipped ? documentRect.maxY : documentRect.minY
            let visibleEnd = clip.isFlipped ? visible.maxY : visible.minY
            #expect(abs(visibleEnd - documentEnd) <= 1)
            let section = rows.reduce(CGRect.null) { $0.union($1) }
            let endRow = try #require(rows.last)
            #expect(visible.insetBy(dx: -1, dy: -1).contains(section))
            #expect(visible.insetBy(dx: -1, dy: -1).contains(rect))
            #expect(content.frame.width <= visible.width + 1)
            #expect(abs(visible.origin.y - original.y) > 1)
            let rowClearance = clip.isFlipped ? visible.maxY - endRow.maxY : endRow.minY - visible.minY
            print("A04 VMess \(name) viewport \(visible), document \(documentRect), section \(section), final row \(endRow), password \(rect), end delta \(abs(visibleEnd - documentEnd)), last row clearance \(rowClearance)")
            try captureEditorViewport(host, name: "a04-88-vmess-\(name)-bottom")

            clip.scroll(to: original)
            scroll.reflectScrolledClipView(clip)
            await layoutEditor(host)
            #expect(abs(clip.bounds.origin.y - original.y) <= 1)
        }
    }

}

#endif

@Test @MainActor func local44ProtocolMenuLastSelection() async throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    let initial = try EditorProtocol.ss.document(name: "Fixture", values: [:])
    let view = EditorView(model: model, profile: StoredProfile(document: initial), creating: true)
    try await withHiddenEditor(view, width: 680, height: 520) { host in
        let popup = try #require(descendants(of: host, matching: NSPopUpButton.self).first {
            $0.accessibilityLabel() == "Protocol"
        })
        let menu = try #require(popup.menu)
        let last = try #require(menu.items.last)
        #expect(menu.items.count == EditorView.creationPickerChoices.count)
        #expect(last.title == "Naive QUIC")
        try #require(last.isEnabled)
        print("A04 protocol menu \(menu.items.count) rows, intrinsic height \(menu.size.height), last \(last.title)")
        try captureEditorViewport(host, name: "a04-67-protocol-first-selection")
        menu.performActionForItem(at: menu.index(of: last))
        await layoutEditor(host)
        // The creation form replaces its AppKit picker when the selected protocol changes.
        let updatedPopup = try #require(descendants(of: host, matching: NSPopUpButton.self).first {
            $0.accessibilityLabel() == "Protocol"
        })
        #expect(updatedPopup.titleOfSelectedItem == "Naive QUIC")
        try captureEditorViewport(host, name: "a04-67-protocol-last-selection")
    }
}

@MainActor private func withHiddenEditor<Content: View>(
    _ view: Content, width: CGFloat, height: CGFloat, run: (NSView) async throws -> Void
) async throws {
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let host = NSHostingView(rootView: view.frame(width: width, height: height).environment(\.colorScheme, .light))
    host.frame = frame
    host.appearance = NSAppearance(named: .aqua)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    await layoutEditor(host)
    #expect(!window.isVisible)
    try await run(host)
}

@MainActor private func layoutEditor(_ view: NSView) async {
    for _ in 0..<4 {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        view.layoutSubtreeIfNeeded()
    }
}

@MainActor private func descendants<T: NSView>(of view: NSView, matching type: T.Type) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: $0, matching: type) }
}

@MainActor private func captureEditorViewport(_ view: NSView, name: String) throws {
    guard let output = ProcessInfo.processInfo.environment["BIMERON_A04_VIEWPORT_DIR"] else { return }
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appending(path: name + ".png"), options: .atomic)
}
