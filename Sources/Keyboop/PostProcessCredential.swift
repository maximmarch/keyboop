import Foundation
import Security

/// The legacy preference is removed only after the keychain acknowledges the write.
final class PostProcessCredential {
    typealias Read = () -> (OSStatus, String?)
    typealias Write = (String) -> OSStatus

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let read: Read
    private let write: Write
    private let legacyKey = "voicePostProcessAPIKey"

    init(defaults: UserDefaults, read: @escaping Read, write: @escaping Write) {
        self.defaults = defaults
        self.read = read
        self.write = write
    }

    static let shared: PostProcessCredential = {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "ru.keyboop.app") + ".postprocess",
            kSecAttrAccount as String: "external-server"
        ]
        return PostProcessCredential(defaults: .standard, read: {
            var lookup = query
            lookup[kSecReturnData as String] = true
            var value: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &value)
            return (status, (value as? Data).flatMap { String(data: $0, encoding: .utf8) })
        }, write: { value in
            if value.isEmpty {
                let status = SecItemDelete(query as CFDictionary)
                return status == errSecItemNotFound ? errSecSuccess : status
            }
            let attributes = [kSecValueData as String: Data(value.utf8)]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            let item = query.merging(attributes) { _, new in new }
            return SecItemAdd(item as CFDictionary, nil)
        })
    }()

    func value() -> String {
        lock.withLock {
            let (status, current) = read()
            if status == errSecSuccess, let current {
                defaults.removeObject(forKey: legacyKey)
                return current
            }
            guard let legacy = defaults.string(forKey: legacyKey) else { return "" }
            if status == errSecItemNotFound, write(legacy) == errSecSuccess {
                defaults.removeObject(forKey: legacyKey)
            }
            return legacy
        }
    }

    func save(_ value: String) -> Bool {
        lock.withLock {
            guard write(value) == errSecSuccess else { return false }
            defaults.removeObject(forKey: legacyKey)
            return true
        }
    }
}
