import Foundation

public struct SubscriptionRefresh: Sendable {
    public struct Version: Codable, Equatable, Sendable {
        public let id: UUID
        public let revision: UUID

        public init(id: UUID, revision: UUID = UUID()) {
            self.id = id
            self.revision = revision
        }
    }

    public enum Failure: Error { case stale, unavailable }

    public let expected: Version
    public let bytes: Data
    public let selectedIndex: Int?

    static func entryKey(_ object: Any) throws -> Data {
        guard object is [String: Any], JSONSerialization.isValidJSONObject(object) else {
            throw Failure.unavailable
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // Keep rejected slots as nil. Keys must include the complete entry and original remarks.
    public init(expected: Version, bytes: Data, previousKey: Data?, inspectedKeys: [Data?]) throws {
        guard inspectedKeys.contains(where: { $0 != nil }) else { throw Failure.unavailable }
        self.expected = expected
        self.bytes = bytes
        let matches = inspectedKeys.indices.lazy.filter { previousKey != nil && inspectedKeys[$0] == previousKey }
        selectedIndex = matches.prefix(2).count == 1 ? matches.first : nil
    }

    // Run synchronously inside the library actor. Publish only after the atomic write returns.
    public func commit(current: Version?, write: (Version, Data, Int?) throws -> Void) throws -> Version {
        guard current == expected else { throw Failure.stale }
        let next = Version(id: expected.id)
        try write(next, bytes, selectedIndex)
        return next
    }
}
