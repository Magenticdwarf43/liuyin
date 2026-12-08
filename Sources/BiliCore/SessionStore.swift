import Foundation
import Security

public enum SessionStore {
    private static func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.local.BiliAudio", kSecAttrAccount as String: account]
    }

    public static func load(account: String = "bilibili-session") throws -> [String: String] {
        var request = query(account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let data = result as? Data else { throw BiliError.message("无法读取本机登录信息（\(status)）。") }
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    public static func save(_ cookies: [String: String], account: String = "bilibili-session") throws {
        let data = try JSONEncoder().encode(cookies)
        var status = SecItemUpdate(query(account: account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var request = query(account: account)
            request[kSecValueData as String] = data
            request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(request as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw BiliError.message("无法安全保存登录信息（\(status)）。") }
    }

    public static func clear(account: String = "bilibili-session") throws {
        let status = SecItemDelete(query(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw BiliError.message("无法清除本机登录信息（\(status)）。") }
    }
}
