import Foundation

struct PacketTunnelSnapshot: Decodable {
    struct Status: Decodable {
        struct SessionInfo: Decodable {
            let id: String
            let profile_name: String?
        }
        let Session: SessionInfo?
        let LastError: String
    }
    struct Statistics: Decodable {
        let bytes_up: Int64
        let bytes_down: Int64
    }
    let status: Status
    let stats: Statistics
}
