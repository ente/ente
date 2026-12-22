import Foundation
import Security

public struct Keychain: Sendable {
    public enum Access: Sendable {
        case whenUnlocked, afterFirstUnlock, whenPasscodeSet

        var attribute: CFString {
            switch self {
            case .whenUnlocked: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            case .afterFirstUnlock: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            case .whenPasscodeSet: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
            }
        }
    }

    public let group: String
    public let access: Access

    public init(group: String, access: Access) {
        self.group = group
        self.access = access
    }

    public func item(service: String, key: String) -> KeychainItem {
        KeychainItem(service: service, key: key, keychain: self)
    }
}

public struct KeychainItem: Sendable {
    public let service: String
    public let key: String

    fileprivate let keychain: Keychain

    public func read() throws -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        guard let data = result as? Data else { throw KeychainError.invalidData }
        return data
    }

    public func write(_ data: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: keychain.access.attribute,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError.status(status) }
        let insertion = query.merging(attributes) { _, value in value }
        let added = SecItemAdd(insertion as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError.status(added) }
    }

    public func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: keychain.group,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccount as String: key,
        ]
    }
}

public enum KeychainError: Error {
    case status(OSStatus)
    case invalidData
}
