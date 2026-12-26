import CryptoKit
import Foundation

// Compiled only into the system extension. The user's Keychain never leaves the GUI.
struct SystemAckStore: AckStore {
    let profile: UUID
    let file: URL

    init(profile: UUID, token: Data, directory: URL = .applicationSupportDirectory) throws {
        guard token.count == 32 else { throw AckError.unavailable }
        self.profile = profile
        let name = SHA256.hash(data: token + Data(profile.uuidString.utf8)).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent(name + ".ack")
    }

    func read() throws -> Data {
        do {
            let data = try Data(contentsOf: file)
            guard !data.isEmpty, data.count <= 1024,
                  try JSONDecoder().decode(StopAck.self, from: data).profile_id == profile else { throw AckError.conflict }
            return data
        } catch CocoaError.fileReadNoSuchFile { return Data() }
    }

    func replace(_ expected: StopAck?, with next: StopAck?) throws {
        let fd = open(file.deletingLastPathComponent().appendingPathComponent("stop.lock").path,
                      O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AckError.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw AckError.unavailable }
        let data = try read()
        let current = data.isEmpty ? nil : try JSONDecoder().decode(StopAck.self, from: data)
        guard current == expected else { throw AckError.conflict }
        if let next {
            guard next.profile_id == profile else { throw AckError.conflict }
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
        } else {
            try FileManager.default.removeItem(at: file)
        }
    }
}
