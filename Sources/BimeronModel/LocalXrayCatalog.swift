import Foundation

// Offline preflight only. C01 does not expose CheckSettings to the app.
public enum LocalXrayCatalog {
    private typealias Source = LocalXraySource
    private static let protocols = Set(["vless", "hysteria", "shadowsocks", "freedom", "blackhole"])

    public static func inspect(_ bytes: Data) throws -> LocalXraySource.Inspection {
        let parsed = try parse(bytes)
        if let array = parsed.root as? [Any] {
            return .array(array.indices.map { index in
                entry(array[index], size: parsed.records[index].count + Self.envelopeOverhead)
            })
        }
        return .object(entry(parsed.root, size: (parsed.records.first?.count ?? 0) + Self.envelopeOverhead))
    }

    public static func objects(_ bytes: Data) throws -> [Any] {
        let root = try parse(bytes).root
        return root as? [Any] ?? [root]
    }

    public static func selectedEnvelope(for source: LocalXraySource, selection: LocalXraySource.Selection,
                                        currentBytes: Data) throws -> Data {
        let index = try source.checkedIndex(for: selection, currentBytes: currentBytes)
        let parsed = try parse(currentBytes)
        let entries = parsed.root as? [Any] ?? [parsed.root]
        guard entries.indices.contains(index), parsed.records.indices.contains(index),
              entries[index] is [String: Any]
        else { throw Source.Failure.unavailable }
        let selected = parsed.records[index]
        guard selected.count + envelopeOverhead <= 65536 else { throw Source.Failure.tooLarge }
        guard selected.first == 123, selected.last == 125,
              (try? JSONSerialization.jsonObject(with: Data(selected))) is [String: Any]
        else { throw Source.Failure.unavailable }
        var record = envelopePrefix
        record.append(contentsOf: selected)
        record.append(125)
        return record
    }

    private static let envelopePrefix = Data(#"{"version":1,"kind":"XRAY_JSON","config":"#.utf8)
    private static let envelopeOverhead = envelopePrefix.count + 1

    private static func entry(_ value: Any, size: Int) -> Source.Entry {
        guard let config = value as? [String: Any] else { return .init(remarks: nil, rejectionCode: "entry_invalid") }
        let remarks = config["remarks"] as? String
        guard size <= 65536 else { return .init(remarks: remarks, rejectionCode: "source_limit_exceeded") }
        guard let outbounds = config["outbounds"] as? [[String: Any]], !outbounds.isEmpty,
              let dns = config["dns"] as? [String: Any], let servers = dns["servers"] as? [String],
              !servers.isEmpty, servers.allSatisfy({ $0.hasPrefix("https://") })
        else { return .init(remarks: remarks, rejectionCode: "entry_invalid") }
        guard outbounds.allSatisfy({ protocols.contains($0["protocol"] as? String ?? "") })
        else { return .init(remarks: remarks, rejectionCode: "unsupported_xray_feature") }
        var seen = Set<String>()
        let names = outbounds.compactMap { $0["protocol"] as? String }.filter { seen.insert($0).inserted }
        return .init(remarks: remarks, rejectionCode: graphIssue(config, outbounds: outbounds), outboundProtocols: names)
    }

    private static func graphIssue(_ config: [String: Any], outbounds: [[String: Any]]) -> String? {
        var tags = Set<String>()
        for outbound in outbounds {
            guard let tag = outbound["tag"] as? String, !tag.isEmpty else { continue }
            guard tags.insert(tag).inserted else { return "entry_invalid" }
        }
        func matches(_ selectors: [String]?) -> Bool {
            guard let selectors, !selectors.isEmpty else { return false }
            return selectors.allSatisfy { prefix in !prefix.isEmpty && tags.contains { $0.hasPrefix(prefix) } }
        }
        let routing = config["routing"] as? [String: Any] ?? [:]
        let rules = routing["rules"] as? [[String: Any]] ?? []
        let definitions = routing["balancers"] as? [[String: Any]] ?? []
        if config["routing"] != nil && config["routing"] as? [String: Any] == nil
            || routing["rules"] != nil && routing["rules"] as? [[String: Any]] == nil
            || routing["balancers"] != nil && routing["balancers"] as? [[String: Any]] == nil {
            return "entry_invalid"
        }
        var balancers = Set<String>()
        for balancer in definitions {
            guard let tag = balancer["tag"] as? String, !tag.isEmpty, balancers.insert(tag).inserted
            else { return "entry_invalid" }
            let fallback = balancer["fallbackTag"] as? String ?? ""
            guard matches(balancer["selector"] as? [String]), fallback.isEmpty || tags.contains(fallback)
            else { return "unresolved_outbound_tag" }
        }
        for rule in rules {
            let outbound = rule["outboundTag"] as? String ?? ""
            let balancer = rule["balancerTag"] as? String ?? ""
            guard outbound.isEmpty != balancer.isEmpty else { return "entry_invalid" }
            guard outbound.isEmpty ? balancers.contains(balancer) : tags.contains(outbound)
            else { return "unresolved_outbound_tag" }
        }
        if let burst = config["burstObservatory"] as? [String: Any],
           !matches(burst["subjectSelector"] as? [String]) { return "unresolved_outbound_tag" }
        return nil
    }

    private static func parse(_ bytes: Data) throws -> (root: Any, records: [ArraySlice<UInt8>]) {
        guard bytes.count <= Source.byteLimit else { throw Source.Failure.tooLarge }
        guard String(data: bytes, encoding: .utf8) != nil else { throw Source.Failure.invalidUTF8 }
        var buffer = Array(bytes)
        if buffer.starts(with: [0xEF, 0xBB, 0xBF]) {
            buffer.replaceSubrange(0..<3, with: [32, 32, 32])
        }
        func syntax(_ offset: Int) -> Source.Failure {
            let prefix = buffer.prefix(max(0, offset))
            return .syntax(line: 1 + prefix.count(where: { $0 == 10 }),
                           column: prefix.count - (prefix.lastIndex(of: 10) ?? -1))
        }
        // Blank comments without shifting UTF-8 offsets or interpreting URL slashes.
        var i = 0
        var quoted = false
        var rootArray = false
        var depth = 0
        var start: Int?
        var ranges: [Range<Int>] = []
        func whitespace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
        while i < buffer.count {
            if quoted && buffer[i] == 92 { i += 2; continue }
            if !quoted, buffer[i] == 47, i + 1 < buffer.count,
               buffer[i + 1] == 47 || buffer[i + 1] == 42 {
                let commentStart = i
                let block = buffer[i + 1] == 42
                i += 2
                if block {
                    while i + 1 < buffer.count && !(buffer[i] == 42 && buffer[i + 1] == 47) { i += 1 }
                    guard i + 1 < buffer.count else { throw syntax(commentStart) }
                    i += 2
                } else {
                    while i < buffer.count && buffer[i] != 10 && buffer[i] != 13 { i += 1 }
                }
                for j in commentStart..<i where buffer[j] != 10 && buffer[j] != 13 { buffer[j] = 32 }
                continue
            }
            if !quoted {
                let byte = buffer[i]
                if depth == 0, start == nil, !whitespace(byte) {
                    rootArray = byte == 91
                    if !rootArray { start = i }
                } else if rootArray && depth == 1 {
                    if byte == 44 || byte == 93 {
                        if let first = start { ranges.append(first..<i) }
                        start = nil
                    } else if start == nil && !whitespace(byte) {
                        start = i
                    }
                }
                if byte == 91 || byte == 123 { depth += 1 }
                if byte == 93 || byte == 125 { depth -= 1 }
            }
            if buffer[i] == 34 { quoted.toggle() }
            i += 1
        }
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: Data(buffer))
        } catch {
            throw syntax((error as NSError).userInfo["NSJSONSerializationErrorIndex"] as? Int ?? 0)
        }
        if !rootArray, let start { ranges = [start..<buffer.count] }
        let records = ranges.map { range -> ArraySlice<UInt8> in
            var end = range.upperBound
            while end > range.lowerBound && whitespace(buffer[end - 1]) { end -= 1 }
            return buffer[range.lowerBound..<end]
        }
        if let array = root as? [Any] {
            guard rootArray, records.count == array.count else { throw Source.Failure.unavailable }
        } else {
            guard !rootArray, root is [String: Any], records.count == 1 else { throw Source.Failure.unavailable }
        }
        return (root, records)
    }
}
