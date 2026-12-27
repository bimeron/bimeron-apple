import CryptoKit
import Darwin
import Foundation

public struct LocalXraySource: Sendable {
    public static let byteLimit = 4 * 1024 * 1024

    public enum Origin: String, Codable, Sendable { case text, file, https }
    public enum Failure: Error, Equatable {
        case invalidFile, changedShape, tooLarge, invalidUTF8, emptyGroup, unavailable, stale, wrongOrigin
        case syntax(line: Int, column: Int)
    }

    public struct Entry: Sendable {
        public let remarks: String?
        public let suggestedName: String?
        public let rejectionCode: String?

        public let outboundProtocols: [String]

        public init(remarks: String?, rejectionCode: String? = nil, outboundProtocols: [String] = []) {
            self.outboundProtocols = outboundProtocols
            self.remarks = remarks
            let name = remarks?.trimmingCharacters(in: .whitespacesAndNewlines)
            suggestedName = name == "" ? nil : name
            self.rejectionCode = rejectionCode
        }
    }

    // The inspector reports every slot in source order, including rejected and duplicate entries.
    public enum Inspection: Sendable {
        case object(Entry)
        case array([Entry])
    }

    public struct Selection: Codable, Equatable, Sendable {
        public let version: Data
        public let index: Int
    }

    public let origin: Origin
    public let bytes: Data
    public let version: Data
    public let isGroup: Bool
    public let entries: [Entry]
    public private(set) var selection: Selection?
    public var hasUsableEntries: Bool { entries.contains { $0.rejectionCode == nil } }

    public static func readFile(_ url: URL) throws -> Data {
        try readRegularFile(url, limit: byteLimit)
    }

    static func readRegularFile(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL else { throw Failure.invalidFile }
        let fd = url.withUnsafeFileSystemRepresentation { open($0!, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW) }
        guard fd >= 0 else { throw Failure.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.invalidFile }
        guard info.st_size <= limit else { throw Failure.tooLarge }
        var data = Data()
        while let chunk = try handle.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw Failure.tooLarge }
        }
        return data
    }

    public init(origin: Origin, bytes: Data, restoring saved: Selection? = nil,
                keepingUnavailableGroup: Bool = false,
                inspect: (Data) throws -> Inspection) throws {
        guard bytes.count <= Self.byteLimit else { throw Failure.tooLarge }
        guard String(data: bytes, encoding: .utf8) != nil else { throw Failure.invalidUTF8 }
        self.origin = origin
        self.bytes = bytes
        version = Data(SHA256.hash(data: bytes))
        switch try inspect(bytes) {
        case .object(let entry):
            isGroup = false
            entries = [entry]
            if origin != .https, entry.rejectionCode == nil { selection = Selection(version: version, index: 0) }
        case .array(let entries):
            guard !entries.isEmpty else { throw Failure.emptyGroup }
            isGroup = true
            self.entries = entries
        }
        if let saved {
            do {
                try validate(saved)
                selection = saved
            } catch Failure.unavailable where keepingUnavailableGroup && isGroup {
                selection = nil
            }
        }
    }

    private func validate(_ choice: Selection) throws {
        guard choice.version == version else { throw Failure.stale }
        guard entries.indices.contains(choice.index), entries[choice.index].rejectionCode == nil
        else { throw Failure.unavailable }
    }

    public mutating func select(_ index: Int, persist: (Selection) throws -> Void) throws {
        let choice = Selection(version: version, index: index)
        try validate(choice)
        try persist(choice)
        selection = choice
    }

    public func choosing(_ index: Int, savedSource: Self?) throws -> (preview: Self, saveImmediately: Bool) {
        var preview = self
        try preview.select(index) { _ in }
        return (preview, savedSource?.origin == origin && savedSource?.bytes == bytes)
    }

    public func replacing(with data: Data, from input: Origin,
                          inspect: (Data) throws -> Inspection) throws -> Self {
        guard origin != .https, input == origin, origin == .text || isGroup else { throw Failure.wrongOrigin }
        let updated = try Self(origin: origin, bytes: data, restoring: data == bytes ? selection : nil,
                               keepingUnavailableGroup: true, inspect: inspect)
        guard origin != .file || updated.isGroup else { throw Failure.changedShape }
        return updated
    }

    // Check the saved choice against the same snapshot that Core inspected.
    public func checkedIndex(for saved: Selection, currentBytes: Data) throws -> Int {
        guard saved == selection, currentBytes == bytes else { throw Failure.stale }
        try validate(saved)
        return saved.index
    }
}
