import Darwin
import Foundation
import Security

enum LockVault {
  static let configKey = "lock_config"
  static let stateKey = "lock_state"

  private static func query(for key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "io.ente.lock",
      kSecAttrAccount as String: key,
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrSynchronizable as String: false,
      kSecAttrAccessGroup as String: Bundle.main.object(
        forInfoDictionaryKey: "EnteLockKeychainGroup") as! String,
    ]
  }

  static func read(key: String) throws -> String? {
    var request = query(for: key)
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess,
      let data = result as? Data,
      let value = String(data: data, encoding: .utf8)
    else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return value
  }

  static func write(_ value: String, key: String) throws {
    let data = Data(value.utf8)
    let base = query(for: key)
    let status = SecItemUpdate(
      base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var request = base
      request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      request[kSecValueData as String] = data
      let added = SecItemAdd(request as CFDictionary, nil)
      guard added == errSecSuccess else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(added))
      }
    } else if status != errSecSuccess {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    guard try read(key: key) == value else {
      throw NSError(domain: "io.ente.lock", code: -1)
    }
  }

  static func remove(key: String) throws {
    let status = SecItemDelete(query(for: key) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    guard try read(key: key) == nil else {
      throw NSError(domain: "io.ente.lock", code: -2)
    }
  }

  static func bootClockMillis() -> Int64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC_RAW, &ts)
    return Int64(ts.tv_sec) * 1000 + Int64(ts.tv_nsec) / 1_000_000
  }
}
