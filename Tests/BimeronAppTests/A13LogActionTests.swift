import AppKit
import SwiftUI
import Foundation
import Testing
@testable import BimeronApp

@Test @MainActor func logActionsClearLiveEntriesAndSaveTheOpenReview() throws {
    let settings = try IsolatedAppSettings()
    let model = try isolatedActionModel(settings: settings)
    model.record(DiagnosticEvent(source: .gui, kind: .profileSave, outcome: .success, attemptID: nil))
    model.record("fixture key=secret https://example.invalid /Users/fixture/key 🔐")

    let log = LogView(model: model)
    let opened = try #require(log.snapshotForExport())
    let safe = opened.text(includeFreeText: false, format: .eventLog)
    #expect(safe.contains("source=gui"))
    for fragment in ["secret", "https://", "/Users/"] {
        #expect(!safe.contains(fragment))
    }

    log.clear()
    #expect(model.log.isEmpty)
    #expect(log.snapshotForExport() == nil)
    #expect(opened.text(includeFreeText: false, format: .eventLog) == safe)

    let destination = URL(fileURLWithPath: "/virtual/Bimeron-log.txt")
    var written: [String] = []
    let cancelled = DiagnosticExportView.saveReviewed(safe, destination: { nil }) { content, _ in
        written.append(content)
    }
    #expect(cancelled == .cancelled)
    #expect(written.isEmpty)
    let failed = DiagnosticExportView.saveReviewed(safe, destination: { destination }) { _, _ in
        throw CocoaError(.fileWriteNoPermission)
    }
    #expect(failed == .failed)
    let saved = DiagnosticExportView.saveReviewed(safe, destination: { destination }) { content, url in
        #expect(url == destination)
        written.append(content)
    }
    #expect(saved == .saved)
    #expect(written == [safe])
}

@Test @MainActor func logCopiesNativeSelectionAcrossEntriesAndKeepsItOnAppend() throws {
    let model = try isolatedActionModel(settings: IsolatedAppSettings())
    model.record("🔐 first")
    model.record("second " + String(repeating: "x", count: 300))
    let log = LogView(model: model)
    let host = NSHostingView(rootView: log.frame(width: 540, height: 360))
    host.frame.size = NSSize(width: 540, height: 360)
    host.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        return view.subviews.lazy.compactMap(find).first
    }
    let view = try #require(find(host))
    #expect(!view.isEditable && view.isSelectable)
    #expect(view.string == log.displayedText)
    #expect(view.textContainer?.widthTracksTextView == true)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let text = view.string as NSString
    let start = text.range(of: "first").location
    let end = NSMaxRange(text.range(of: "second"))
    let range = NSRange(location: start, length: end - start)
    view.setSelectedRange(range)
    model.record("third")
    host.layoutSubtreeIfNeeded()
    #expect(view.string.hasSuffix("third"))
    #expect(view.selectedRange() == range)
    #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
    #expect(board.string(forType: .string) == text.substring(with: range))
    view.selectAll(nil)
    board.clearContents()
    #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
    #expect(board.string(forType: .string) == log.displayedText)
}
