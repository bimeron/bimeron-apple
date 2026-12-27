import SwiftUI

struct LocalXrayEditor: View {
    @Binding var text: String
    let jump: Int?

    var body: some View {
        ConfigTextEditor(text: $text, accessibilityLabel: "Xray JSON",
                         errorCaret: jump, syntaxColors: Self.colors, outlinedFocus: true)
    }

    private static let tokens = try! NSRegularExpression(
        pattern: #"("(?:\\[\s\S]|[^"\\])*")(?=\s*:)|"(?:\\[\s\S]|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
    )

    static let highlightByteLimit = 64 * 1024
    static let highlightTokenLimit = 1024

    static func colors(_ text: String) -> [(NSRange, NSColor)] {
        guard text.utf8.prefix(highlightByteLimit + 1).count <= highlightByteLimit else { return [] }
        let source = text as NSString
        var result: [(NSRange, NSColor)] = []
        var exceeded = false
        tokens.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let match else { return }
            if result.count == highlightTokenLimit {
                exceeded = true
                stop.pointee = true
                return
            }
            let color: NSColor
            if source.character(at: match.range.location) == 47 {
                color = .secondaryLabelColor
            } else {
                color = match.range(at: 1).location != NSNotFound ? .systemPurple : .systemTeal
            }
            result.append((match.range, color))
        }
        return exceeded ? [] : result
    }

    // Parser columns count UTF-8 bytes. AppKit positions count UTF-16 code units.
    nonisolated static func caret(in text: String, line: Int, column: Int) -> Int? {
        guard line > 0, column > 0 else { return nil }
        let bytes = text.utf8
        var start = bytes.startIndex
        for _ in 1..<line {
            guard let newline = bytes[start...].firstIndex(of: 10) else { return nil }
            start = bytes.index(after: newline)
        }
        let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
        var target = bytes.index(start, offsetBy: column - 1, limitedBy: end) ?? end
        while target < end && target > start && bytes[target] & 0xC0 == 0x80 {
            target = bytes.index(before: target)
        }
        return String(decoding: bytes[..<target], as: UTF8.self).utf16.count
    }
}
