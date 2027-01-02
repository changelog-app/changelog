import Core
import Foundation
import Security

enum PhoneCredentials {
  static let deviceService = "com.kivarsha.changelog.device"
  static let authService = "supabase.gotrue.swift"

  static func erase() throws {
    try erase(delete: SecItemDelete)
  }

  static func erase(delete: (CFDictionary) -> OSStatus) throws {
    for query in queries {
      let status = delete(query)
      Report.keychain(.deleteKeys, status, fine: errSecItemNotFound)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw AccountRequestError.unavailable
      }
    }
  }

  static func verifyAbsent() throws {
    try verifyAbsent { SecItemCopyMatching($0, nil) }
  }

  static func verifyAbsent(copy: (CFDictionary) -> OSStatus) throws {
    // SDK currentSession also returns nil for undecodable or inaccessible Keychain items.
    // Check OSStatus directly, including sessions belonging to a previous project configuration.
    for query in queries {
      guard copy(query) == errSecItemNotFound else {
        throw AccountRequestError.unavailable
      }
    }
  }

  /// Only the App Group is named. Everything else is in the app's own group, where iOS keeps what
  /// names none. Its name starts with a prefix that no build setting knows before signing, and iOS
  /// refuses every call that names it wrong (ADR 0028).
  private static var queries: [CFDictionary] {
    let services = [authService, deviceService, WidgetCredentials.service]
    let credentials = services.map { service in
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      ]
      if service == WidgetCredentials.service {
        query[kSecAttrAccessGroup as String] = WidgetCredentials.group
      }
      return query as CFDictionary
    }
    // The keys in iCloud Keychain stay: deleting one there deletes it on every device (ADR 0028).
    return [LogKeychain.Place.phone.query as CFDictionary] + credentials
  }
}
