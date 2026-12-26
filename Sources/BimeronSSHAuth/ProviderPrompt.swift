import Foundation

public enum ProviderPrompt: Equatable, Sendable, CustomDebugStringConvertible {
    case ssh(SSHAuthChallenge)
    case redirect(SSConfRedirect)

    var id: String {
        switch self {
        case .ssh(let question): question.id
        case .redirect(let redirect): redirect.id
        }
    }

    public var debugDescription: String { "ProviderPrompt(<redacted>)" }
}

public struct SSConfRedirect: Equatable, Sendable, CustomDebugStringConvertible {
    public let id: String
    public let from: String
    public let to: String

    public init(id: String, from: String, to: String) throws {
        guard SSHAuthChallenge.validID(id), from != to,
              Self.isOrigin(from), Self.isOrigin(to) else { throw SSHAuthError.invalidChallenge }
        self.id = id
        self.from = from
        self.to = to
    }

    // Only canonical HTTPS origins may appear in the consent sheet.
    private static func isOrigin(_ value: String) -> Bool {
        guard value.utf8.count <= 512, value.utf8.allSatisfy({ (33...126).contains($0) }),
              !value.contains("%"), value.hasPrefix("https://"),
              let url = URLComponents(string: value), let host = url.host, !host.isEmpty,
              host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || ".-[:]".utf8.contains($0) })
        else { return false }
        if let port = url.port, !(1...65535).contains(port) || port == 443 { return false }
        return value == "https://" + host + (url.port.map { ":\($0)" } ?? "")
    }

    public var debugDescription: String { "SSConfRedirect(<redacted>)" }
}

public struct SSConfRequest: Sendable, Equatable, CustomDebugStringConvertible {
    public let scope: SSHAuthScope
    public let redirect: SSConfRedirect
    public let deadline: Date
    public var debugDescription: String { "SSConfRequest(<redacted>)" }
}
