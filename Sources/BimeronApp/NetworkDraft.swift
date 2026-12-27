import BimeronModel
import BimeronCoreCLI
import Network
import Foundation

struct NetworkDraft {
    struct Server: Equatable {
        var url = ""
        var bootstrap = ""

        static let presets = [
            ("Cloudflare", Server(url: "https://cloudflare-dns.com/dns-query", bootstrap: "1.1.1.1, 1.0.0.1")),
            ("Google", Server(url: "https://dns.google/dns-query", bootstrap: "8.8.8.8, 8.8.4.4")),
            ("AdGuard DNS", Server(url: "https://dns.adguard-dns.com/dns-query", bootstrap: "94.140.14.14, 94.140.15.15"))
        ]
    }

    enum ProbeMode { case automatic, disabled, custom }
    enum Field: Error, Equatable {
        case name, mtu, ipv6, dns(Int), server(Int), bootstrap(Int), probe(Int)
    }

    let original: ConfigDocument
    let wireGuardFields: [String: String]?
    var name: String
    var mtu: String
    var ipv6: String
    var addresses: [String]
    var encrypted = false
    var servers: [Server] = []
    var probeMode = ProbeMode.automatic
    var probes: [String] = []

    init(_ document: ConfigDocument, wireGuardFields: [String: String]? = nil) {
        original = document
        self.wireGuardFields = wireGuardFields
        name = document.value("Interface", "Name") ?? ""
        mtu = (wireGuardFields == nil ? document.value("Interface", "MTU") : wireGuardFields?["Interface/MTU"]) ?? ""
        ipv6 = document.value("Interface", "IPv6") ?? ""
        addresses = Self.addresses(wireGuardFields == nil ? document.value("Interface", "DNS") : wireGuardFields?["Interface/DNS"])
        let urls = document.value("Interface", "DoH").map(Self.split) ?? []
        let groups = document.value("Interface", "DoHBootstrap").map(Self.split) ?? []
        encrypted = !urls.isEmpty || !groups.isEmpty
        servers = (0..<max(urls.count, groups.count)).map { i in
            Server(url: i < urls.count ? urls[i] : "",
                   bootstrap: i < groups.count ? groups[i].replacing("|", with: ",") : "")
        }
    }

    init(_ output: Output, wireGuardFields: [String: String]? = nil) {
        self.init(output.profile, wireGuardFields: wireGuardFields)
        probeMode = output.probeMode
        probes = output.probes
    }

    private static func addresses(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return split(value)
    }

    var vpn: Bool { original.mode == "vpn" }
    var killSwitch: Bool { original.value("Interface", "KillSwitch") == "true" }
    var listener: String? { original.value("Interface", "Listen") }

    private static func split(_ list: String) -> [String] {
        list.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func unicast(_ value: String) -> Data? {
        guard !value.utf8.contains(0), !value.contains("%") else { return nil }
        if let ip = IPv4Address(value) {
            let bytes = ip.rawValue
            guard (1...223).contains(bytes[0]), bytes[0] != 127, !bytes.starts(with: [169, 254]) else { return nil }
            return bytes
        }
        guard let ip = IPv6Address(value), !ip.isLoopback, !ip.isLinkLocal, !ip.isMulticast,
              !ip.isIPv4Mapped, ip.rawValue.contains(where: { $0 != 0 }) else { return nil }
        return ip.rawValue
    }

    private static func endpoint(_ value: String) -> String? {
        guard https(value, doh: true), let parts = URLComponents(string: value),
              var host = parts.host?.lowercased(), IPv4Address(host) == nil,
              !value.lowercased().hasPrefix("https://"+host+":/") else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        guard host.count <= 253, IPv4Address(host) == nil,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  (1...63).contains($0.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-") &&
                  $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return host + ":" + String(parts.port ?? 443) + parts.percentEncodedPath
    }

    private static func https(_ value: String, doh: Bool) -> Bool {
        guard !value.contains(where: { $0.isWhitespace || ",;|\\#".contains($0) }),
              let parts = URLComponents(string: value, encodingInvalidCharacters: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              let host = parts.host, !host.isEmpty, parts.url != nil,
              (1...65535).contains(parts.port ?? 443) else { return false }
        return !doh || (parts.query == nil && !parts.path.isEmpty)
    }

    var error: Field? {
        guard vpn else { return nil }
        if name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { return .name }
        let hasV6 = wireGuardFields?["Interface/Address"]?.contains(":") == true
        let range = wireGuardFields == nil ? 1280...1500 : (hasV6 ? 1280 : 576)...9000
        if !mtu.isEmpty && (!mtu.utf8.allSatisfy({ (48...57).contains($0) }) || !range.contains(Int(mtu) ?? 0)) { return .mtu }
        if !["", "enable", "disable"].contains(ipv6) { return .ipv6 }
        if let dnsError { return dnsError }
        if probeMode == .custom {
            if probes.isEmpty { return .probe(0) }
            for (i, url) in probes.enumerated() where i >= 8 || !Self.https(url, doh: false) { return .probe(i) }
        }
        return nil
    }

    var dnsError: Field? {
        for (i, address) in addresses.enumerated() {
            if i >= 4 || Self.unicast(address)?.count != 4 || addresses.prefix(i).contains(address) {
                return .dns(i)
            }
        }
        if encrypted {
            if servers.isEmpty { return .server(0) }
            var seen = Set<String>()
            for (i, server) in servers.enumerated() {
                guard i < 4, let key = Self.endpoint(server.url), seen.insert(key).inserted else { return .server(i) }
                let ips = Self.split(server.bootstrap)
                let unique = Set(ips.compactMap(Self.unicast))
                if ips.count > 4 || unique.count != ips.count || (ipv6 == "disable" && !unique.contains { $0.count == 4 }) { return .bootstrap(i) }
            }
        }
        return nil
    }

    struct Output {
        let profile: ConfigDocument
        let probeMode: ProbeMode
        let probes: [String]
    }

    func documents() throws -> Output {
        if let error { throw error }
        guard vpn else { return Output(profile: original, probeMode: probeMode, probes: probes) }
        var result = original
        func update(_ doc: inout ConfigDocument, _ key: String, _ value: String) {
            guard value != (doc.value("Interface", key) ?? "") else { return }
            if value.isEmpty { doc.remove("Interface", key) }
            else { doc.set("Interface", key, value) }
        }
        update(&result, "Name", name)
        update(&result, "IPv6", ipv6)
        let previous = NetworkDraft(original)
        if servers != previous.servers || encrypted != previous.encrypted {
            update(&result, "DoH", encrypted ? servers.map { $0.url }.joined(separator: ",") : "")
            let groups = servers.map { Self.split($0.bootstrap).joined(separator: "|") }
            update(&result, "DoHBootstrap", encrypted ? groups.joined(separator: ",") : "")
        }
        if wireGuardFields == nil {
            update(&result, "MTU", mtu)
            if addresses != Self.addresses(result.value("Interface", "DNS")) {
                update(&result, "DNS", addresses.joined(separator: ", "))
            }
        }
        return Output(profile: result, probeMode: probeMode, probes: probes)
    }

    func wireGuardEdits() throws -> [WGEdit] {
        if let error { throw error }
        guard vpn, let wireGuardFields else { return [] }
        var edits: [WGEdit] = []
        if mtu != (wireGuardFields["Interface/MTU"] ?? "") {
            edits.append(WGEdit("Interface", "MTU", mtu))
        }
        if addresses != Self.addresses(wireGuardFields["Interface/DNS"]) {
            edits.append(WGEdit("Interface", "DNS", addresses.joined(separator: ", ")))
        }
        return edits
    }

}

extension NetworkDraft {
    enum Blocker: Error, Equatable {
        case mode, protection, invalid(Field), unsupportedDoH, unsupportedProbes, unknownScope, outsideScope(Field)
    }

    func launchBlocker(supportsDoH: Bool = false, supportsProbes: Bool = false,
                       allowedIP: ((String) -> Bool)? = nil) -> Blocker? {
        if !vpn { return .mode }
        if killSwitch { return .protection }
        if let error { return .invalid(error) }
        if encrypted && !supportsDoH { return .unsupportedDoH }
        if probeMode != .automatic && !supportsProbes { return .unsupportedProbes }
        if wireGuardFields != nil {
            guard let allowedIP else { return .unknownScope }
            if encrypted {
                for (i, server) in servers.enumerated() {
                    for ip in Self.split(server.bootstrap) where ipv6 != "disable" || !ip.contains(":") {
                        if !allowedIP(ip) { return .outsideScope(.bootstrap(i)) }
                    }
                }
            } else {
                // Core supplies these resolvers when the WireGuard source omits DNS.
                let resolvers = addresses.isEmpty ? ["1.1.1.1", "1.0.0.1"] : addresses
                if let i = resolvers.firstIndex(where: { !allowedIP($0) }) {
                    return .outsideScope(.dns(i))
                }
            }
        }
        return nil
    }

    static func allowedIPMatcher(_ value: String?) -> ((String) -> Bool)? {
        guard let value else { return nil }
        let entries = split(value)
        let prefixes: [(Data, Int)] = entries.compactMap { entry in
            let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let bytes = addressBytes(String(parts[0])),
                  let bits = Int(parts[1]), (0...(bytes.count * 8)).contains(bits) else { return nil }
            return (bytes, bits)
        }
        guard prefixes.count == entries.count else { return nil }
        return { address in
            guard let bytes = addressBytes(address) else { return false }
            return prefixes.contains { network, bits in
                guard network.count == bytes.count else { return false }
                let whole = bits / 8
                guard network.prefix(whole) == bytes.prefix(whole) else { return false }
                let partial = bits % 8
                return partial == 0 || (network[whole] ^ bytes[whole]) >> (8 - partial) == 0
            }
        }
    }

    private static func addressBytes(_ address: String) -> Data? {
        guard !address.contains("%"), !address.utf8.contains(0) else { return nil }
        return IPv4Address(address)?.rawValue ?? IPv6Address(address)?.rawValue
    }

    enum ProbeResult {
        case response(status: Int, redirected: Bool)
        case timeout, dnsFailure, outsideAllowedIPs

        var reachable: Bool {
            if case .response(204, false) = self { return true }
            return false
        }
    }
}
