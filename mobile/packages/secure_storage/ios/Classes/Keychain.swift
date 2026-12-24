import Foundation
import Security

enum Keychain {
  static func read(key: String, service: String?, group: String?, synchronizable: Bool) throws -> String? {
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrAccount: key,
      kSecAttrSynchronizable: synchronizable,
      kSecReturnData: true,
    ]
    query[kSecAttrService] = service
    query[kSecAttrAccessGroup] = group
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
    }
    return value
  }
}
