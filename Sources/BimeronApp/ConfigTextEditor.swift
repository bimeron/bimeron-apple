import AppKit
import SwiftUI

struct ConfigTextEditor: NSViewRepresentable {
    @Binding var text: String
    var accessibilityLabel: String = ""

    var errorLine: Int?
    var errorCaret: Int?
    var syntaxColors: ((String) -> [(NSRange, NSColor)])?
    var profileAppearance = false
    var outlinedFocus = false

    private static let editorFont = NSFont(name: "Courier New", size: NSFont.systemFontSize)
        ?? NSFont.userFixedPitchFont(ofSize: NSFont.systemFontSize)
        ?? NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static let boldEditorFont = NSFont(name: "Courier New Bold", size: NSFont.systemFontSize)
        ?? editorFont

    func makeNSView(context: Context) -> NSScrollView {
        let view: NSTextView = outlinedFocus ? OutlinedTextView() : NSTextView()
        view.delegate = context.coordinator
        view.setAccessibilityLabel(accessibilityLabel)
        view.isEditable = context.environment.isEnabled
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.allowsUndo = true
        view.font = profileAppearance ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : Self.editorFont
        view.textContainerInset = profileAppearance ? NSSize(width: 2, height: 5) : NSSize(width: 8, height: 8)
        view.backgroundColor = .textBackgroundColor
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.string = text
        context.coordinator.highlight(view)

        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        if let outlined = view as? OutlinedTextView {
            scroll.focusRingType = .none
            outlined.focusRingType = .none
            outlined.updateOutline(focused: false)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isEditable = context.environment.isEnabled
        view.setAccessibilityLabel(accessibilityLabel)
        context.coordinator.parent = self
        defer {
            if let errorCaret, context.coordinator.selectedCaret != errorCaret {
                let range = NSRange(location: min(max(0, errorCaret), (view.textStorage?.length ?? 0)), length: 0)
                view.window?.makeFirstResponder(view)
                view.setSelectedRange(range)
                view.scrollRangeToVisible(range)
            }
            context.coordinator.selectedCaret = errorCaret
            if let errorLine, context.coordinator.selectedLine != errorLine {
                let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
                if lines.indices.contains(errorLine - 1) {
                    let range = NSRange(lines[errorLine - 1].startIndex..<lines[errorLine - 1].endIndex, in: text)
                    view.setSelectedRange(range)
                    view.scrollRangeToVisible(range)
                }
            }
            context.coordinator.selectedLine = errorLine
        }
        guard !Self.sameBytes(context.coordinator.appliedText, text) else { return }
        context.coordinator.appliedText = text
        let selection = view.selectedRange()
        view.string = text
        view.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
        context.coordinator.highlight(view)
    }

    nonisolated static func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
        let identicalBuffer = lhs.utf8.withContiguousStorageIfAvailable { left in
            rhs.utf8.withContiguousStorageIfAvailable { right in
                left.count == right.count && left.baseAddress == right.baseAddress
            } ?? false
        } ?? false
        return identicalBuffer || lhs.utf8.elementsEqual(rhs.utf8)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private final class OutlinedTextView: NSTextView {
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateOutline(focused: window?.firstResponder === self)
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { updateOutline(focused: true) }
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { updateOutline(focused: false) }
            return accepted
        }

        func updateOutline(focused: Bool) {
            guard let scroll = enclosingScrollView else { return }
            scroll.wantsLayer = true
            scroll.layer?.borderWidth = 1
            scroll.layer?.borderColor = (focused ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var selectedLine: Int?
        var selectedCaret: Int?
        private var hasSyntaxColors = false
        var parent: ConfigTextEditor
        var appliedText: String

        init(_ parent: ConfigTextEditor) {
            self.parent = parent
            appliedText = parent.text
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(textView)
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(textView)
            case #selector(NSResponder.insertTabIgnoringFieldEditor(_:)):
                textView.insertText("\t", replacementRange: textView.selectedRange())
            default:
                return false
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let text = view.string
            appliedText = text
            parent.text = text
            highlight(view, text: text)
        }

        @MainActor func highlight(_ view: NSTextView, text: String? = nil) {
            guard let storage = view.textStorage else { return }
            if let syntaxColors = parent.syntaxColors {
                let colors = syntaxColors(text ?? appliedText)
                if hasSyntaxColors {
                    let whole = NSRange(location: 0, length: storage.length)
                    view.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
                }
                for (range, color) in colors {
                    view.layoutManager?.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
                }
                hasSyntaxColors = !colors.isEmpty
                return
            }
            let source = view.string as NSString
            let whole = NSRange(location: 0, length: source.length)
            let profile = parent.profileAppearance
            let regular = profile ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) : ConfigTextEditor.editorFont
            let bold = profile ? NSFont.monospacedSystemFont(ofSize: 13, weight: .bold) : ConfigTextEditor.boldEditorFont
            let sectionColor = profile ? NSColor.systemBlue : NSColor.systemTeal
            let valueColor = profile ? NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? .systemGreen : NSColor(srgbRed: 0.13, green: 0.44, blue: 0.28, alpha: 1)
            } : NSColor.systemBlue
            storage.beginEditing()
            storage.setAttributes([
                .font: regular,
                .foregroundColor: NSColor.textColor
            ], range: whole)
            source.enumerateSubstrings(in: whole, options: .byLines) { line, range, _, _ in
                guard let line else { return }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                    storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
                } else if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                    storage.addAttributes([
                        .foregroundColor: sectionColor,
                        .font: bold
                    ], range: range)
                } else if let equal = line.firstIndex(of: "=") {
                    let keyLength = (line[..<equal] as NSString).length
                    storage.addAttributes([
                        .foregroundColor: NSColor.systemPurple,
                        .font: bold
                    ], range: NSRange(location: range.location, length: keyLength))
                    let value = line[line.index(after: equal)...] as NSString
                    if value.length > 0 {
                        storage.addAttribute(.foregroundColor, value: valueColor,
                                             range: NSRange(location: range.location + keyLength + 1, length: value.length))
                    }
                }
            }
            storage.endEditing()
        }
    }
}
