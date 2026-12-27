import Foundation
import Security

extension TunnelAckReader {
    private static func query(_ account: String) throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "RLKeychainGroup") as? String,
              !group.isEmpty else { throw TunnelBarrierError.unconfirmed }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: "BimeronCoreStopAck.v1",
            kSecAttrAccount as String: account
        ]
    }

    static func issueTicket(_ id: String) throws {
        var item = try query("initial")
        item[kSecValueData as String] = Data(id.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw TunnelBarrierError.unconfirmed
        }
    }

    static func deleteInitial(_ id: String) throws {
        let item = try query("initial")
        guard SecItemDelete(item as CFDictionary) == errSecSuccess else {
            throw TunnelBarrierError.unconfirmed
        }
    }

    static func deleteAll() throws {
        for account in ["current", "enrolled", "initial"] {
            let status = SecItemDelete(try query(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw TunnelBarrierError.unconfirmed
            }
        }
    }

    static func sharedGroup() -> Self {
        Self { account in
            var query = try query(account.rawValue)
            query[kSecReturnData as String] = true
            var value: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &value)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = value as? Data else { throw TunnelBarrierError.unconfirmed }
            return data
        }
    }
}
