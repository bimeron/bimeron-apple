import Foundation
import Darwin

public struct StoredProfile: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var document: ConfigDocument
    let fileSnapshot: FileSnapshot?

    struct FileSnapshot: Sendable {
        let bytes: Data
        private let device: dev_t
        private let inode: ino_t

        init(bytes: Data, info: stat) {
            self.bytes = bytes
            device = info.st_dev
            inode = info.st_ino
        }

        func matches(_ info: stat) -> Bool {
            device == info.st_dev && inode == info.st_ino
        }
    }

    public init(id: UUID = UUID(), document: ConfigDocument) {
        self.init(id: id, document: document, fileSnapshot: nil)
    }

    init(id: UUID, document: ConfigDocument, fileSnapshot: FileSnapshot?) {
        self.id = id
        self.document = document
        self.fileSnapshot = fileSnapshot
    }

    public static func == (left: Self, right: Self) -> Bool {
        left.id == right.id && left.document == right.document
    }
}
