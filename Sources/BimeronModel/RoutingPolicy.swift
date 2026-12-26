import Darwin
import Foundation

public enum RouteAction: String, CaseIterable, Sendable {
    case proxy, direct, block
}

public enum AllowedIPsMode: String, CaseIterable, Sendable {
    case direct, block, ignore, only

    public var usesRules: Bool { self != .only }
}

/// Scope of a known destination according to the peer's prefixes.
public enum PeerScope: Sendable {
    case inside, outside, outsideIPv6WithIPv4OnlyCoverage
}

extension ConfigDocument {
    public var startsWithLANBypass: Bool {
        guard let first = rules.first, first.enabled, first.type == "CIDR", first.action == "direct",
              let prefixes = try? RoutingRule.editedPrefixes(first.destination) else { return false }
        return Self.lanPrefixKeys(prefixes) == Self.lanPrefixKeys(Self.lanPrefixes)
    }

    private static func lanPrefixKeys(_ list: String) -> Set<LANPrefixKey> {
        Set(list.components(separatedBy: ", ").map { prefix in
            let fields = prefix.split(separator: "/", maxSplits: 1)
            var ipv6 = in6_addr()
            if inet_pton(AF_INET6, String(fields[0]), &ipv6) == 1, let length = Int(fields[1]) {
                return .ipv6(withUnsafeBytes(of: ipv6) { Data($0) }, length)
            }
            return .ipv4(prefix)
        })
    }

    private enum LANPrefixKey: Hashable {
        case ipv4(String)
        case ipv6(Data, Int)
    }

    public func allowedIPsMode() throws -> AllowedIPsMode {
        guard let raw = value("Routing", "AllowedIPsMode") else { return .direct }
        guard let mode = AllowedIPsMode(rawValue: raw) else { throw ProfileError.invalid("AllowedIPsMode") }
        return mode
    }

    /// Call only for a confirmed WireGuard or AmneziaWG profile.
    public mutating func setAllowedIPsMode(_ mode: AllowedIPsMode) {
        set("Routing", "AllowedIPsMode", mode.rawValue)
    }

    /// Editor preview for known matches. Core remains responsible for DNS and packet routing.
    public func routeAction(scope: PeerScope?, ipv6DisabledForDestination: Bool = false,
                            matches: (RoutingRule) throws -> Bool) throws -> RouteAction {
        if ipv6DisabledForDestination { return .block }
        guard let scope else { throw ProfileError.missing("AllowedIPs") }
        let mode = try allowedIPsMode()
        if mode.usesRules {
            guard formEditingIssue == nil else { throw ProfileError.invalid("Rule") }
            let first = try rules.first { rule in
                guard rule.enabled else { return false }
                return try matches(rule)
            }
            let raw = first?.action ?? value("Routing", "Default") ?? "proxy"
            guard let action = RouteAction(rawValue: raw) else { throw ProfileError.invalid("Action") }
            if action != .proxy || mode == .ignore { return action }
        }
        switch scope {
        case .inside: return .proxy
        case .outside: return mode == .block ? .block : .direct
        case .outsideIPv6WithIPv4OnlyCoverage: return .block
        }
    }

}

extension RoutingRule {
    /// Normalize only edited fields so opening a document never rewrites imported literals.
    public static func editedPrefixes(_ input: String) throws -> String {
        guard input.rangeOfCharacter(from: .controlCharacters) == nil else { throw ProfileError.invalid("CIDR") }
        return try input.split(separator: ",", omittingEmptySubsequences: false).map { part in
            let token = part.trimmingCharacters(in: .whitespaces)
            let fields = token.split(separator: "/", omittingEmptySubsequences: false)
            guard fields.count <= 2 else { throw ProfileError.invalid("CIDR") }
            let address = String(fields[0])
            var v4 = in_addr()
            var v6 = in6_addr()
            let isIPv4 = inet_pton(AF_INET, address, &v4) == 1
            guard isIPv4 || inet_pton(AF_INET6, address, &v6) == 1 else { throw ProfileError.invalid("CIDR") }
            let width = isIPv4 ? 32 : 128
            if fields.count == 1 { return "\(address)/\(width)" }
            guard fields[1].utf8.allSatisfy({ (48...57).contains($0) }),
                  let length = Int(fields[1]), length <= width else { throw ProfileError.invalid("CIDR") }
            return token
        }.joined(separator: ", ")
    }
}

extension RoutingRule {
    public func isSupported(wireGuard: Bool) -> Bool {
        !wireGuard || !enabled || type == "CIDR" || type == "Domain"
    }

    public func validatedDestination() throws -> String {
        guard destination.rangeOfCharacter(from: .controlCharacters) == nil else { throw ProfileError.invalid(type) }
        switch type {
        case "GeoIP", "GeoSite":
            let groups = destination.split(separator: ",", omittingEmptySubsequences: false)
            guard groups.allSatisfy({ group in
                let id = group.trimmingCharacters(in: .whitespaces)
                return !id.isEmpty && !id.contains(where: { $0.isWhitespace })
            }) else { throw ProfileError.invalid(type) }
            return destination
        case "CIDR": return try Self.editedPrefixes(destination)
        case "Domain":
            guard !destination.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty,
                  !destination.contains(where: { $0.isWhitespace || "/*:\u{0}".contains($0) }) else {
                throw ProfileError.invalid("Domain")
            }
            return destination
        default: throw ProfileError.invalid("Rule")
        }
    }
}
