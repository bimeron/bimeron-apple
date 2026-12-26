import Foundation

public struct GeoGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let topic: String

    public static func topics(in catalog: [Self]) -> [String] {
        Set(catalog.map(\.topic).filter { !$0.isEmpty }).sorted()
    }

    public init(id: String, name: String, topic: String) {
        self.id = id
        self.name = name
        self.topic = topic
    }
}

public struct GeoSelection: Sendable, Equatable {
    public enum Availability: Sendable { case available, unknown, missing }
    public let kind: GeoDataKind
    public var selected: Set<String>

    public init(kind: GeoDataKind, selected: Set<String> = []) {
        self.kind = kind
        self.selected = selected
    }

    public func matches(_ memberships: Set<String>) -> Bool {
        !Set(selected.map { $0.lowercased() }).isDisjoint(with: memberships.map { $0.lowercased() })
    }

    public func contains(_ id: String) -> Bool {
        selected.contains { $0.lowercased() == id.lowercased() }
    }

    public mutating func setMembership(_ id: String, enabled: Bool) {
        if enabled {
            if !contains(id) { selected.insert(id) }
        } else {
            selected = selected.filter { $0.lowercased() != id.lowercased() }
        }
    }

    /// Keep saved IDs visible even when the current database no longer lists them.
    public func rows(catalog: [GeoGroup], installed: Set<String>?, topic: String? = nil,
                     search: String = "", selectedOnly: Bool = false) -> [(GeoGroup, Availability)] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedByID = Dictionary(selected.sorted().map { ($0.lowercased(), $0) },
                                   uniquingKeysWith: { first, _ in first })
        let installedIDs = installed.map { Set($0.map { $0.lowercased() }) }
        var seen = Set<String>()
        let known = catalog.compactMap { group -> GeoGroup? in
            let key = group.id.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return GeoGroup(id: savedByID[key] ?? group.id, name: group.name, topic: group.topic)
        }
        let extras = savedByID.values.filter { !seen.contains($0.lowercased()) }.sorted().map {
            GeoGroup(id: $0, name: $0, topic: "")
        }
        return (known + extras).compactMap { group in
            guard !selectedOnly || savedByID[group.id.lowercased()] != nil else { return nil }
            if query.isEmpty {
                guard kind == .geoip || selectedOnly || topic == nil || group.topic == topic else { return nil }
            } else if !group.name.localizedCaseInsensitiveContains(query)
                        && !group.id.localizedCaseInsensitiveContains(query) { return nil }
            return (group, installedIDs.map { $0.contains(group.id.lowercased()) ? .available : .missing } ?? .unknown)
        }
    }
}

/// The picker edits a copy and commits only against the selection it opened.
public struct GeoSelectionDraft: Sendable {
    public let original: GeoSelection
    public var selection: GeoSelection

    public init(_ original: GeoSelection) {
        self.original = original
        selection = original
    }

    public func confirmed(against current: GeoSelection) -> GeoSelection? {
        guard current == original, selection.kind == original.kind else { return nil }
        return selection
    }
}

public enum GeoApplyChoice: Sendable {
    case later, now

    public func shouldRestart<Session: Equatable>(expected: Session?, current: Session?) -> Bool {
        self == .now && expected != nil && expected == current
    }
}
