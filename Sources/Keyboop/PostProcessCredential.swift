import Foundation
import Security

final class PostProcessCredential {
    typealias Read = (String) -> (OSStatus, String?)
    typealias Write = (String, String) -> OSStatus

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let read: Read
    private let write: Write
    private let migrationOrigin: String
    private let oldAccount = "external-server"
    private let oldPreference = "voicePostProcessAPIKey"
    private let migrated = "voicePostProcessCredentialMigrated"

    init(defaults: UserDefaults, read: @escaping Read, write: @escaping Write) {
        self.defaults = defaults
        self.read = read
        self.write = write
        let binding = "voicePostProcessLegacyOrigin"
        if let saved = defaults.string(forKey: binding) {
            migrationOrigin = saved
        } else {
            let url = defaults.string(forKey: "voicePostProcessBaseURL") ?? PostProcessResponsePolicy.defaultBaseURL
            migrationOrigin = Self.origin(url) ?? ""
            defaults.set(migrationOrigin, forKey: binding)
        }
    }

    static func origin(_ address: String) -> String? {
        guard let url = PostProcessResponsePolicy.makeChatCompletionsURL(from: address),
              let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    static let shared: PostProcessCredential = {
        let service = (Bundle.main.bundleIdentifier ?? "ru.keyboop.app") + ".postprocess"
        func query(_ account: String) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
             kSecAttrAccount as String: account]
        }
        return PostProcessCredential(defaults: .standard, read: { account in
            var lookup = query(account)
            lookup[kSecReturnData as String] = true
            var value: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &value)
            return (status, (value as? Data).flatMap { String(data: $0, encoding: .utf8) })
        }, write: { account, value in
            let lookup = query(account)
            if value.isEmpty {
                let status = SecItemDelete(lookup as CFDictionary)
                return status == errSecItemNotFound ? errSecSuccess : status
            }
            let attributes = [kSecValueData as String: Data(value.utf8)]
            let status = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            return SecItemAdd(lookup.merging(attributes) { _, new in new } as CFDictionary, nil)
        })
    }()

    private func retireLegacy() {
        defaults.set(true, forKey: migrated)
        defaults.removeObject(forKey: oldPreference)
        _ = write(oldAccount, "")
    }

    func value(for address: String) -> String {
        guard let origin = Self.origin(address) else { return "" }
        return lock.withLock {
            let (status, current) = read(origin)
            guard origin == migrationOrigin, !defaults.bool(forKey: migrated) else { return current ?? "" }
            if status == errSecSuccess, let current {
                retireLegacy()
                return current
            }
            guard status == errSecItemNotFound else { return "" }
            let (oldStatus, key) = read(oldAccount)
            guard oldStatus == errSecSuccess || oldStatus == errSecItemNotFound else { return "" }
            guard let legacy = key ?? defaults.string(forKey: oldPreference) else { return "" }
            if write(origin, legacy) == errSecSuccess { retireLegacy() }
            return legacy
        }
    }

    func save(_ value: String, for address: String) -> Bool {
        guard let origin = Self.origin(address) else { return false }
        return lock.withLock {
            guard write(origin, value) == errSecSuccess else { return false }
            if origin == migrationOrigin, !defaults.bool(forKey: migrated) { retireLegacy() }
            return true
        }
    }
}
