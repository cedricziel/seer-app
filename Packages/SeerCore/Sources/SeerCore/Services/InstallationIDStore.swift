import Foundation
import Security

/// A random ID kept in this device's Keychain only: never synced, and not
/// carried to another device by a backup.
struct InstallationIDStore {
    private let service: String
    private let account: String
    private let read: ([String: Any]) -> (OSStatus, Data?)
    private let add: ([String: Any]) -> OSStatus

    init(
        service: String = "com.cedricziel.seer.telemetry",
        account: String = "installation_id",
        read: @escaping ([String: Any]) -> (OSStatus, Data?) = { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result as? Data)
        },
        add: @escaping ([String: Any]) -> OSStatus = { item in
            SecItemAdd(item as CFDictionary, nil)
        }
    ) {
        self.service = service
        self.account = account
        self.read = read
        self.add = add
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    func existingID() -> String? {
        let (status, data) = readItem(query)
        return status == errSecSuccess ? decodeID(data) : nil
    }

    func installationID() -> String? {
        let (status, data) = readItem(query)
        if status == errSecSuccess {
            return decodeID(data)
        }
        guard status == errSecItemNotFound else { return nil }

        let identifier = UUID().uuidString
        var item = query
        item[kSecValueData as String] = Data(identifier.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        switch add(item) {
        case errSecSuccess:
            return identifier
        case errSecDuplicateItem:
            // Another caller may have created the item after our initial read.
            let (status, data) = readItem(query)
            return status == errSecSuccess ? decodeID(data) : nil
        default:
            return nil
        }
    }

    private func readItem(_ query: [String: Any]) -> (OSStatus, Data?) {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return read(query)
    }

    private func decodeID(_ data: Data?) -> String? {
        guard let data,
              let identifier = String(data: data, encoding: .utf8),
              UUID(uuidString: identifier) != nil else { return nil }
        return identifier
    }
}
