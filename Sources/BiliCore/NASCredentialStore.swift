import Foundation
import Security

public enum NASCredentialStore {
    private static func query(for id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.local.BiliAudio.nas", kSecAttrAccount as String: id.uuidString]
    }

    public static func save(_ password: String, for id: UUID) throws {
        let attributes: [String: Any] = [kSecValueData as String: Data(password.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(for: id) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(for: id).merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw BiliError.message("无法安全保存 NAS 密码（\(status)）。") }
    }

    public static func load(for id: UUID) throws -> String {
        var request = query(for: id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { throw BiliError.message("未找到 NAS 密码，请重新输入。") }
        guard status == errSecSuccess, let data = result as? Data, let password = String(data: data, encoding: .utf8) else { throw BiliError.message("无法读取本机 NAS 密码（\(status)）。") }
        return password
    }

    public static func delete(for id: UUID) throws {
        let status = SecItemDelete(query(for: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw BiliError.message("无法删除本机 NAS 密码（\(status)）。") }
    }
}
