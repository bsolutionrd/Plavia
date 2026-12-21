import Foundation
import Security

/// Sesión sensible. Sin access group (IPA resignado en otro Mac).
/// Si Keychain falla (p.ej. -34018), cae a archivo con protección de datos.
enum KeychainStore {
    enum Key: String {
        case ytCookie = "plavia.ytCookie"
        case spotifySpdc = "plavia.spotifySpdc"
        case spotifyBearer = "plavia.spotifyBearer"
    }

    private static let service = Bundle.main.bundleIdentifier ?? "com.music.plavia"

    @discardableResult
    static func set(_ value: String, for key: Key) -> Bool {
        guard let data = value.data(using: .utf8) else {
            AccountLog.error("Keychain set \(key.rawValue): encoding failed")
            return false
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrService as String: service,
        ]
        let deleteStatus = SecItemDelete(query as CFDictionary)
        AccountLog.info("Keychain delete \(key.rawValue): OSStatus \(deleteStatus)")
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        // Sin kSecAttrAccessGroup: el IPA lo vuelven a firmar otros equipos.
        let status = SecItemAdd(add as CFDictionary, nil)
        AccountLog.info("Keychain set \(key.rawValue): OSStatus \(status) len=\(value.count)")
        if status == errSecSuccess { return true }
        AccountLog.error("Keychain set \(key.rawValue) failed OSStatus \(status); using protected file")
        return writeProtectedFile(data, for: key)
    }

    static func get(_ key: Key) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let text = String(data: data, encoding: .utf8) {
            AccountLog.info("Keychain get \(key.rawValue): OSStatus \(status) found len=\(text.count)")
            return text
        }
        AccountLog.info("Keychain get \(key.rawValue): OSStatus \(status)")
        if let file = readProtectedFile(for: key) {
            AccountLog.info("Protected file get \(key.rawValue): found len=\(file.count)")
            return file
        }
        if status != errSecItemNotFound {
            AccountLog.error("Keychain get \(key.rawValue) failed OSStatus \(status); no file fallback")
        }
        return nil
    }

    static func remove(_ key: Key) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrService as String: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        AccountLog.info("Keychain remove \(key.rawValue): OSStatus \(status)")
        let url = protectedURL(for: key)
        try? FileManager.default.removeItem(at: url)
    }

    private static func protectedDir() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Plavia/Secure", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        return dir
    }

    private static func protectedURL(for key: Key) -> URL {
        protectedDir().appendingPathComponent("\(key.rawValue).bin")
    }

    private static func writeProtectedFile(_ data: Data, for key: Key) -> Bool {
        let url = protectedURL(for: key)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            AccountLog.info("Protected file set \(key.rawValue): ok len=\(data.count)")
            return true
        } catch {
            AccountLog.error("Protected file set \(key.rawValue): \(error.localizedDescription)")
            return false
        }
    }

    private static func readProtectedFile(for key: Key) -> String? {
        let url = protectedURL(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
