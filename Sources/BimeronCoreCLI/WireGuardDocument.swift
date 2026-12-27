import Foundation

public struct WGCapabilities: Decodable, Sendable {
    public let supported: Bool
    public let protocols: [String]?
    public let awgVersions, keyOperations, uriSchemes: [String]?
    public let documentApi: Int?
    public let reserved: Bool?

    public func supports(_ version: String) -> Bool {
        supported && protocols?.contains(version.isEmpty ? "wireguard" : "amneziawg") == true &&
            (version.isEmpty || awgVersions?.contains(version) == true)
    }
}

public struct WGProblem: Decodable, Sendable {
    public let code: String
    public let section, field: String?
    public let line: Int?
}

public enum WGFailure: Error {
    case transport, unsupported, invalidResponse, invalidDocument, oversized
    case rejected([WGProblem])
}

public struct WGEdit: Encodable, Sendable {
    let op = "set_field"
    public let section, key, value: String

    public init(_ section: String, _ key: String, _ value: String) {
        self.section = section
        self.key = key
        self.value = value
    }

    public static func reserved(_ bytes: [String]) throws -> Self {
        guard bytes.count == 3 else { throw WGFailure.invalidDocument }
        if bytes.allSatisfy(\.isEmpty) { return Self("Peer", "Reserved", "") }
        let values = bytes.compactMap(UInt8.init)
        guard values.count == 3 else { throw WGFailure.invalidDocument }
        return Self("Peer", "Reserved", values.map(String.init).joined(separator: ", "))
    }
}

public struct WGDocument: Sendable {
    public let text, version: String
    public let name, fieldsError: String?
    public let fields: [String: String]
    public let problems: [WGProblem]
    public let allowed: Coverage

    public struct Coverage: Decodable, Sendable {
        public let prefixes: [String]?
        public let ipv4, ipv6, coverage: String
    }

    public func validated(for backend: WGCapabilities) throws -> String {
        guard fieldsError == nil, problems.isEmpty else { throw WGFailure.invalidDocument }
        guard backend.supports(version), fields["Peer/Reserved"] == nil || backend.reserved == true else { throw WGFailure.unsupported }
        return text
    }

    /// Apply to a fresh AccessKey section through the host's document editor.
    /// The packet backend cannot follow a File reference.
    public func packetFields(for backend: WGCapabilities) throws -> [String: String] {
        _ = try validated(for: backend)
        var result = ["Type": "wireguard"]
        for (path, value) in fields {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  (parts[0] == "Interface" && (["PrivateKey", "Address", "DNS", "ListenPort", "MTU"] + Mode.v31.keys).contains(String(parts[1]))) ||
                  (parts[0] == "Peer" && ["PublicKey", "PresharedKey", "Endpoint", "AllowedIPs", "PersistentKeepalive", "Reserved"].contains(String(parts[1]))),
                  result.updateValue(value, forKey: String(parts[1])) == nil else {
                throw WGFailure.invalidResponse
            }
        }
        guard ["PrivateKey", "Address", "PublicKey", "Endpoint", "AllowedIPs"].allSatisfy({
            result[$0]?.isEmpty == false
        }) else { throw WGFailure.invalidDocument }
        return result
    }

    public enum Mode: String, CaseIterable, Sendable {
        case plain = "", v10 = "1.0", v15 = "1.5", v20 = "2.0", v31 = "3.1"

        public var keys: [String] {
            switch self {
            case .plain: []
            case .v10: ["Jc", "Jmin", "Jmax", "S1", "S2", "H1", "H2", "H3", "H4"]
            case .v15: Self.v10.keys + ["I1", "I2", "I3", "I4", "I5"]
            case .v20: Self.v15.keys + ["S3", "S4"]
            case .v31: Self.v20.keys + ["HeaderProtectionKey", "ContentPaddingAddition",
                "RekeyAfterTime", "RekeyTimeout", "RejectAfterTime", "KeepaliveTimeout",
                "MaxHandshakeAttempts", "RandomTrailers", "DisableCookies"]
            }
        }
    }

    // Preview only. The caller must confirm before applying these edits.
    public static func removals(for mode: Mode, fields: [String: String]) -> [WGEdit] {
        var edits = Mode.v31.keys.compactMap { key -> WGEdit? in
            guard let value = fields["Interface/" + key], !value.isEmpty else { return nil }
            let range = ["H1", "H2", "H3", "H4"].contains(key) && value.contains("-")
            return !mode.keys.contains(key) || (range && !mode.keys.contains("S3"))
                ? WGEdit("Interface", key, "") : nil
        }
        if mode != .v31, fields["Peer/PersistentKeepalive"]?.contains("-") == true {
            edits.append(WGEdit("Peer", "PersistentKeepalive", ""))
        }
        return edits
    }
}

public struct WireGuardCLI: Sendable {
    static let responseLimit = 32 << 20
    public typealias Exchange = @Sendable (Data) async throws -> Data
    private let exchange: Exchange
    public let capabilities: WGCapabilities

    private struct Request: Encodable {
        let version = 1
        let op: String
        var text, uri, privateKey: String?
        var operations: [WGEdit]?
    }

    private struct Reply: Decodable {
        let version: Int
        let capabilities: WGCapabilities?
        let error, text, name, awgVersion, fieldsError, format: String?
        let privateKey, publicKey, presharedKey: String?
        let fields: [String: String]?
        let problems: [WGProblem]?
        let allowedIps: WGDocument.Coverage?
    }

    private static func call(_ request: Request, via exchange: Exchange) async throws -> Reply {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let input = try encoder.encode(request)
        guard input.count <= 1 << 20 else { throw WGFailure.oversized }
        let output = try await exchange(input)
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard output.count <= responseLimit, let reply = try? decoder.decode(Reply.self, from: output),
              reply.version == 1 else { throw WGFailure.invalidResponse }
        if reply.error != nil { throw WGFailure.rejected(reply.problems ?? []) }
        return reply
    }

    public init(exchange: @escaping Exchange) async throws {
        let reply = try await Self.call(Request(op: "capabilities"), via: exchange)
        guard let caps = reply.capabilities, caps.supported, caps.documentApi == 1 else {
            throw WGFailure.unsupported
        }
        capabilities = caps
        self.exchange = exchange
    }

    private func document(_ request: Request) async throws -> WGDocument {
        let reply = try await Self.call(request, via: exchange)
        guard reply.format == "wireguard", let version = reply.awgVersion,
              let text = request.op == "inspect" ? request.text : reply.text,
              let problems = reply.problems, let allowed = reply.allowedIps else {
            throw WGFailure.invalidResponse
        }
        return WGDocument(text: text, version: version, name: reply.name, fieldsError: reply.fieldsError,
                          fields: reply.fields ?? [:], problems: problems, allowed: allowed)
    }

    public func isWireGuard(_ text: String) async throws -> Bool {
        let reply = try await Self.call(Request(op: "detect", text: text), via: exchange)
        guard reply.format == "wireguard" || reply.format == "bimeron" else { throw WGFailure.invalidResponse }
        return reply.format == "wireguard"
    }

    /// The library resolves relative references and supplies only the referenced file bytes.
    public func inspect(file: Data) async throws -> WGDocument {
        guard file.count <= 1 << 20 else { throw WGFailure.oversized }
        guard let text = String(data: file, encoding: .utf8) else { throw WGFailure.invalidDocument }
        return try await inspect(text)
    }

    public func inspect(_ text: String) async throws -> WGDocument {
        try await document(Request(op: "inspect", text: text))
    }

    public func importLink(_ uri: String) async throws -> WGDocument {
        guard let scheme = URLComponents(string: uri)?.scheme?.lowercased(),
              capabilities.uriSchemes?.contains(scheme) == true else { throw WGFailure.unsupported }
        return try await document(Request(op: "import_uri", uri: uri))
    }

    public func edit(_ source: WGDocument, _ edits: [WGEdit]) async throws -> WGDocument {
        guard source.fieldsError == nil else { throw WGFailure.invalidDocument }
        return try await document(Request(op: "edit", text: source.text, operations: edits))
    }

    public enum KeyAction: String, Sendable {
        case generate = "generate_keypair", derive = "public_key", preshared = "generate_preshared_key"
    }

    public func generateKeyPair() async throws -> (privateKey: String, publicKey: String) {
        guard capabilities.keyOperations?.contains(KeyAction.generate.rawValue) == true else {
            throw WGFailure.unsupported
        }
        let reply = try await Self.call(Request(op: KeyAction.generate.rawValue), via: exchange)
        guard let privateKey = reply.privateKey, !privateKey.isEmpty,
              let publicKey = reply.publicKey, !publicKey.isEmpty else { throw WGFailure.invalidResponse }
        return (privateKey, publicKey)
    }

    public func key(_ action: KeyAction, privateKey: String? = nil) async throws -> String {
        guard capabilities.keyOperations?.contains(action.rawValue) == true,
              (action == .derive) == (privateKey != nil) else { throw WGFailure.unsupported }
        if action == .generate { return try await generateKeyPair().privateKey }
        let reply = try await Self.call(Request(op: action.rawValue, privateKey: privateKey), via: exchange)
        let result = action == .derive ? reply.publicKey : reply.presharedKey
        guard let result, !result.isEmpty else { throw WGFailure.invalidResponse }
        return result
    }
}
