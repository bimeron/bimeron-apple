import CoreBridge
import Foundation

// Exercise the real Go stop path without starting a tunnel or touching VPN preferences.
@main struct StopSmoke {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = UUID()
        let token = Data(repeating: 5, count: 32)
        let store = try SystemAckStore(profile: profile, token: token, directory: directory)
        let session = StopSession(store: store)
        var sample = Data("[Profile]\nVersion = 1\n[AccessKey]\nSS = ss://YWVzLTI1Ni1nY206c2VjcmV0@127.0.0.1:8388\n".utf8)
        var h = try session.create(profile: profile.uuidString, options: ["stop_initial": NSNumber(value: true)]) {
            sample.withUnsafeMutableBytes { RLCreate($0.baseAddress, Int32($0.count)) }
        }
        let active = try JSONDecoder().decode(StopAck.self, from: store.read())
        precondition(h != 0 && active.state == .active)
        do {
            try store.replace(nil, with: active)
            fatalError("Second initial admission succeeded")
        } catch AckError.conflict {}
        precondition(session.stop(&h) && h == 0)
        let restarted = try SystemAckStore(profile: profile, token: token, directory: directory)
        let result = try JSONDecoder().decode(StopAck.self, from: restarted.read())
        precondition(result.state == .confirmed && result.instance_id == active.instance_id &&
                     result.attempt_id == active.attempt_id && result.profile_id == profile)
        let foreign = try SystemAckStore(profile: profile, token: Data(repeating: 4, count: 32), directory: directory)
        let foreignData = try foreign.read()
        precondition(foreignData.isEmpty)
        do {
            try restarted.replace(active, with: nil)
            fatalError("Stale writer accepted")
        } catch AckError.conflict {}
        print("System provider stop, persistence, isolation and stale writer checks passed")
    }
}
