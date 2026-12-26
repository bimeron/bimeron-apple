import Foundation

/// The profile contains runnable fields. The companion retains the original
/// editable WireGuard text, including comments and line endings.
public enum WireGuardPair {
    private static let marker = "# Bimeron-WireGuard-Source: "

    public static func companion(for document: ConfigDocument, beside profile: URL) throws -> URL? {
        let markers = document.text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(marker) }
        guard !markers.isEmpty else { return nil }
        guard markers.count == 1, let id = UUID(uuidString: String(markers[0].dropFirst(marker.count))) else {
            throw ProfileError.invalid("WireGuard source")
        }
        return profile.deletingLastPathComponent().appending(path: id.uuidString + ".wg")
    }

    public static func materialize(_ wrapper: ConfigDocument, fields: [String: String], source: UUID) throws -> ConfigDocument {
        var document = try ConfigDocument(wrapper.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix(marker) }.joined(separator: "\n"))
        document.removeSection("AccessKey")
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            document.set("AccessKey", key, value)
        }
        return try ConfigDocument(marker + source.uuidString + "\n" + document.text)
    }

    /// Materialization always writes one canonical AccessKey section last.
    /// Require its entire contents to match, including the absence of extra keys.
    public static func validateMaterialized(_ wrapper: ConfigDocument, fields: [String: String]) throws {
        try wrapper.validateLocally()
        let canonical = try materialize(ConfigDocument(""), fields: fields, source: UUID()).text
        guard let section = canonical.range(of: "[AccessKey]\n"),
              wrapper.text.hasSuffix(canonical[section.lowerBound...]) else {
            throw ProfileError.invalid("WireGuard source does not match the profile")
        }
    }

    public static func linkedSource(_ wrapper: ConfigDocument, beside profile: URL) throws -> URL? {
        guard let path = wrapper.value("AccessKey", "File") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else {
            throw ProfileError.invalid("AccessKey.File")
        }
        let base = profile.deletingLastPathComponent().resolvingSymlinksInPath()
        let url = base.appending(path: path).resolvingSymlinksInPath()
        guard url.path.hasPrefix(base.path + "/") else { throw ProfileError.invalid("AccessKey.File") }
        return url
    }

    public static func read(_ url: URL) throws -> Data {
        guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else {
            throw ProfileError.unreadableKey
        }
        return try ConfigDocument.readLimited(url)
    }
}
